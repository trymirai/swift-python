//
//  Created by Anton Spivak
//

import Python
import Synchronization
import Testing

@Test(.timeLimit(.minutes(1)))
private func firstCallbackSeesCompletedStartup() async throws {
    let startup = contextFunction("output") { context in
        let owner = try #require(context.scope as? Python::Session)
        return await owner.startupOutput?.stdout ?? ""
    }
    let session = try await Python::Runtime().session(
        .source("print('ready')"),
        moduleDefinitions: [.init("startup", functions: [startup])],
    )
    defer { await session.close() }

    let source = """
    import startup
    assert await startup.output() == 'ready\\n'
    """
    _ = try await session.evaluate(source, scope: session)
    try await session.reset()
    #expect(await session.startupOutput == nil)
    _ = try await session.evaluate(source, scope: session)
}

@Test(.timeLimit(.minutes(1)))
private func failedStartupPublishesOnlyTheSuccessfulRetry() async throws {
    let startup = """
    import startup
    print('starting')
    if await startup.should_fail():
        raise ValueError('retry')
    """
    let shouldFail = contextFunction("should_fail") { $0.scope as? Bool == true }
    let session = try await Python::Runtime().session(
        .source(startup),
        moduleDefinitions: [.init("startup", functions: [shouldFail])],
        history: .init(),
    )
    defer { await session.close() }

    let failure = try await expectPythonFailure(.exception(.valueError)) {
        _ = try await session.evaluate("pass", scope: true)
    }
    #expect(failure.number == 1)
    #expect(await session.startupOutput == nil)

    try await session.initialize(scope: false)
    #expect(await session.startupOutput?.stdout == "starting\n")
}

// MARK: - Reentrant session operations

@Test(.timeLimit(.minutes(1)))
func callbackCannotAwaitItsOwnSession() async throws {
    let target = Mutex<Python::Session?>(nil)
    defer { target.withLock { $0 = nil } }

    let module = reentryModule { try #require(target.withLock { $0 }) }
    let session = try await Python::Runtime().session(moduleDefinitions: [module])
    defer { await session.close() }

    target.withLock { $0 = session }

    _ = try await session.evaluate("""
    import reentry
    value = 42
    for function in (
        reentry.implicit,
        reentry.read,
        reentry.reset,
        reentry.imports,
        reentry.evaluate,
    ):
        try:
            await function()
        except RuntimeError as error:
            assert 'session is busy' in str(error)
        else:
            raise AssertionError(f"Expected {function.__name__} to reject reentry")
    assert value == 42
    """)
    #expect(try await session.get("value", as: Int.self) == 42)
}

private func reentryModule(
    callbackSession: @escaping @Sendable () throws -> Python::Session,
) -> Python::ModuleDefinition {
    let functions: [Python::ModuleDefinition.Function] = [
        contextFunction("implicit") { _ in
            try await callbackSession().get("value", as: Int.self)
        },
        contextFunction("read") { context in
            try await callbackSession().get("value", as: Int.self, in: context)
        },
        contextFunction("reset") { context in
            try await callbackSession().reset(in: context)
            return Python::Value.none
        },
        contextFunction("imports") { context in
            try await callbackSession().replaceImportPaths([], in: context)
            return Python::Value.none
        },
        contextFunction("evaluate") { context in
            _ = try await callbackSession().evaluate("1", in: context)
            return Python::Value.none
        },
    ]

    return Python::ModuleDefinition("reentry", functions: functions)
}

@Test(.timeLimit(.minutes(1)))
func callbackChainCannotAwaitAnAncestor() async throws {
    let targets = Mutex<(first: Python::Session, second: Python::Session)?>(nil)
    defer { targets.withLock { $0 = nil } }

    let forward = contextFunction("forward") { context in
        let second = try #require(targets.withLock { $0?.second })
        _ = try await second.evaluate("import chain; await chain.back()", in: context)
        return Python::Value.none
    }
    let back = contextFunction("back") { context in
        let first = try #require(targets.withLock { $0?.first })
        return try await first.get("value", as: Int.self, in: context)
    }

    let runtime = try await Python::Runtime()
    let first = try await runtime.session(moduleDefinitions: [.init("chain", functions: [forward])])
    let second = try await runtime.session(moduleDefinitions: [.init("chain", functions: [back])])
    defer {
        await first.close()
        await second.close()
    }

    targets.withLock { $0 = (first, second) }
    _ = try await first.evaluate("""
    import chain
    value = 42
    try:
        await chain.forward()
    except RuntimeError as error:
        assert 'session is busy' in str(error)
    else:
        raise AssertionError("Expected the callback to reject reentry into its ancestor")
    """)
    #expect(try await first.get("value", as: Int.self) == 42)
}

@Test(.timeLimit(.minutes(1)))
func callbackDoesNotWaitForAnotherBusySession() async throws {
    let pause = ExecutionPause()
    let blocked = pause.module(named: "blocked", function: "hold")

    let runtime = try await Python::Runtime()
    let target = try await runtime.session(moduleDefinitions: [blocked])
    try await target.set(42, forKey: "value")

    let read = contextFunction("read") { context in
        do {
            _ = try await target.get("value", as: Int.self, in: context)
            return false
        } catch let error as Python::Failure where error.kind == .busy {
            return true
        }
    }

    let caller = try await runtime.session(moduleDefinitions: [.init("probe", functions: [read])])
    defer {
        await caller.close()
        await target.close()
    }

    let active = try await pause.runUntilPaused {
        try await target.evaluate("import blocked; await blocked.hold()")
    }
    defer { active.cancel() }

    let queued = Task { try await target.get("value", as: Int.self) }
    queued.cancel()
    await #expect(throws: CancellationError.self) { try await queued.value }

    _ = try await caller.evaluate("import probe; was_busy = await probe.read()")
    let wasBusy = try await caller.get("was_busy", as: Bool.self)
    #expect(wasBusy)

    pause.resume()
    _ = try await active.value
    #expect(try await target.get("value", as: Int.self) == 42)
}

private func contextFunction(
    _ name: String,
    operation: @escaping @Sendable (
        Python::Context,
    ) async throws -> any Python::Encodable & Sendable,
) -> Python::ModuleDefinition.Function {
    .init(
        name,
        start: { _, context in
            { [context] in try await operation(context) }
        },
    )
}

// MARK: - Publication and context lifetime

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
private func closingDuringPublicationFinishesQueuedReads(
    sealed: Bool,
) async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    let pause = ExecutionPause()
    let active = try await pause.runUntilPaused {
        try await session.evaluate("answer = 42", committing: { commit in
            if sealed {
                try commit.seal()
            }
            await pause.suspend()
            await session.close()
        })
    }
    defer { active.cancel() }

    let queued = Task.immediate { try await session.get("answer", as: Int.self) }
    pause.resume()
    #expect(try await active.value.end == (sealed ? .finished : .stopped))
    #expect(try await queued.value == 42)
    try await expectPythonFailure(.closed) { try await session.initialize() }
}

@Test
func retainedCommitAndContextLoseTheirAuthority() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    let retained = Mutex<Python::Session.Commit?>(nil)
    _ = try await session.evaluate(
        "value = 42",
        committing: { commit in
            retained.withLock { $0 = commit }
        },
    )
    let commit = try #require(retained.withLock { $0 })
    try expectPythonFailure(.closed) { try commit.seal() }

    let expired = try await session.enqueue { $0 }
    await session.close(in: expired)
    #expect(try await session.get("value", as: Int.self) == 42)
}

@Test
func sessionCallsRequireAnActiveParentCallback() async throws {
    let runtime = try await Python::Runtime()
    let target = try await runtime.session(.source("def answer(): return 42"))
    defer { await target.close() }
    let function: Python::Reference = try await target.get("answer")

    let retained = Mutex<Python::Context?>(nil)
    let capture = contextFunction("capture") { parent in
        retained.withLock { $0 = parent }
        return try await target.call(function, as: Int.self, in: parent)
    }
    let bridge = Python::ModuleDefinition("bridge", functions: [capture])
    let origin = try await runtime.session(moduleDefinitions: [bridge])
    defer { await origin.close() }

    _ = try await origin.evaluate("import bridge; assert await bridge.capture() == 42")

    let expired = try #require(retained.withLock { $0 })
    try await expectPythonFailure(.closed) {
        _ = try await target.call(function, as: Int.self, in: expired)
    }
    try await expectPythonFailure(.closed) {
        _ = try await ReentryScope.read(in: target, from: expired)
    }

    await target.close()
    try await expectPythonFailure(.closed) {
        _ = try await target.call(function, as: Int.self)
    }
}

// MARK: - ReentryScope

@PythonImportedClass(module: "reentry_scope", name: "Probe")
private struct ReentryScope {
    @PythonFunction
    static func read() async throws -> String

    static var module: Python::ModuleDefinition {
        let reporter = contextFunction("report") { context in context.scope as? String ?? "unset" }
        return Python::ModuleDefinition(
            "reentry_scope",
            source: """
            class Probe:
                @staticmethod
                async def read():
                    return await report()
            """,
            functions: [reporter],
        )
    }
}

@Test(.timeLimit(.minutes(1)))
func typedCallsOnlyUseTheScopeSuppliedForTheirSession() async throws {
    let probe = ReentryScope.module
    let runtime = try await Python::Runtime()
    let target = try await runtime.session(moduleDefinitions: [probe])
    defer { await target.close() }

    let read = contextFunction("read") { parent in
        let local = try await ReentryScope.read()
        let host = try await ReentryScope.read(in: target)
        let remote = try await ReentryScope.read(in: target, from: parent)
        let scoped = try await ReentryScope.read(in: target, from: parent, scope: "target")
        return [local, host, remote, scoped]
    }
    let caller = try await runtime.session(moduleDefinitions: [
        probe,
        .init("bridge", functions: [read]),
    ])
    defer { await caller.close() }

    _ = try await caller.evaluate("import bridge; scopes = await bridge.read()", scope: "origin")
    let scopes: [String] = try await caller.get("scopes")
    #expect(scopes == ["origin", "unset", "unset", "target"])

    try await expectPythonFailure(.closed) { _ = try await ReentryScope.read() }
}

@Test(.timeLimit(.minutes(1)))
func inheritedTaskReleasesTheCompletedExport() async throws {
    final class Scope: Sendable {}

    let (release, gate) = AsyncStream<Void>.makeStream()
    let pending = Mutex<Task<Void, Never>?>(nil)
    let start = contextFunction("start") { context in
        #expect(context.scope is Scope)
        let task = Task {
            for await _ in release {}
        }
        pending.withLock { $0 = task }
        return Python::Value.none
    }
    let session = try await Python::Runtime().session(
        moduleDefinitions: [.init("pending", functions: [start])],
    )
    defer {
        gate.finish()
        await session.close()
    }

    weak var observed: Scope?
    do {
        let scope = Scope()
        observed = scope
        _ = try await session.evaluate(
            "import pending; await pending.start()",
            scope: scope,
        )
    }

    let task = try #require(pending.withLock { $0 })
    await session.close()
    #expect(observed == nil)

    gate.finish()
    await task.value
}

@Test(.timeLimit(.minutes(1)))
func anExplicitSessionCallSurvivesAnExpiredInheritedExport() async throws {
    let runtime = try await Python::Runtime()
    let target = try await runtime.session(moduleDefinitions: [ReentryScope.module])
    defer { await target.close() }

    let (release, gate) = AsyncStream<Void>.makeStream()
    let (attempted, signal) = AsyncStream<Void>.makeStream()

    @Sendable
    func readAfterExport() async throws -> String {
        _ = await nextSignal(from: release)

        // The export has returned, so its child may queue a read on the busy target.
        let read = Task.immediate { try await target.get("value", as: Int.self) }
        signal.finish()
        #expect(try await read.value == 42)
        try await expectPythonFailure(.closed) { _ = try await ReentryScope.read() }
        return try await ReentryScope.read(in: target)
    }

    let pending = Mutex<Task<String, any Swift::Error>?>(nil)
    let capture = contextFunction("capture") { _ in
        let task = Task { try await readAfterExport() }
        pending.withLock { $0 = task }
        return true
    }

    let bridge = Python::ModuleDefinition("bridge", functions: [capture])
    let origin = try await runtime.session(moduleDefinitions: [bridge])
    defer {
        gate.finish()
        await origin.close()
    }
    _ = try await origin.evaluate("import bridge; assert await bridge.capture()")
    let task = try #require(pending.withLock { $0 })

    _ = try await target.evaluate("value = 42", committing: { _ in
        gate.finish()
        _ = await nextSignal(from: attempted)
    })
    #expect(try await task.value == "unset")
}

// MARK: - ContextProbe

@PythonImportedClass(module: "builtins", name: "ContextProbe")
private struct ContextProbe {
    @PythonProperty
    static var owner: String

    static var currentOwner: String {
        do {
            return try owner
        } catch let error as Python::Failure where error.kind == .closed {
            return "closed"
        } catch {
            return String(describing: error)
        }
    }

    static func startup(_ name: String) -> Python::Session.Startup {
        .source("""
        import callbacks, builtins

        class ContextProbe:
            owner = "\(name)"

        builtins.ContextProbe = ContextProbe
        """)
    }
}

// MARK: - ContextEvents

private final class ContextEvents: Sendable {
    private let events: Mutex<[String]> = .init([])

    var entries: [String] {
        events.withLock { $0 }
    }

    func record(_ source: String) {
        let owner = ContextProbe.currentOwner
        events.withLock { $0.append("\(source) \(owner)") }
    }

    func recordBusySession(
        _ source: String,
        scope: any Sendable?,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws {
        record(source)
        let session = try #require(scope as? Python::Session, sourceLocation: sourceLocation)
        try await expectPythonFailure(.busy, sourceLocation: sourceLocation) {
            try await session.reset()
        }
    }
}

private func runNestedSession(
    in target: Python::Session,
    recording events: ContextEvents,
) async throws {
    _ = try await target.evaluate(
        """
        await callbacks.nested()
        print("trace", end="")
        """,
        scope: target,
        committing: { _ in
            try await events.recordBusySession("commit", scope: target)
        },
        output: { _, text in
            if text == "trace" {
                events.record("output")
            }
        },
    )
}

@Test(.timeLimit(.minutes(1)))
private func nestedSessionDoesNotInheritTheCallingExport() async throws {
    let runtime = try await Python::Runtime()
    let events = ContextEvents()
    let nested = contextFunction("nested") { context in
        try await events.recordBusySession("export", scope: context.scope)
        return Python::Value.none
    }
    let target = try await runtime.session(
        ContextProbe.startup("target"),
        moduleDefinitions: [.init("callbacks", functions: [nested])],
    )
    defer { await target.close() }

    let start = contextFunction("start") { _ in
        #expect(try ContextProbe.owner == "origin")
        try await runNestedSession(in: target, recording: events)
        #expect(try ContextProbe.owner == "origin")
        return Python::Value.none
    }
    let origin = try await runtime.session(
        ContextProbe.startup("origin"),
        moduleDefinitions: [.init("callbacks", functions: [start])],
    )
    defer { await origin.close() }

    _ = try await origin.evaluate("await callbacks.start()")
    #expect(events.entries == ["export target", "output target", "commit closed"])
}

@Test(.timeLimit(.minutes(1)))
func taskStartedBySynchronousEnqueueCanWaitForTheSession() async throws {
    let session = try await Python::Runtime().session(.source("value = 42"))
    defer { await session.close() }

    let read = try await session.enqueue { _ in
        Task.immediate { try await session.get("value", as: Int.self) }
    }
    #expect(try await read.value == 42)
}
