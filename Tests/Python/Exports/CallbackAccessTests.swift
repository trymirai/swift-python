//
//  Created by Anton Spivak
//

import _NIOFileSystem
private import NIOCore
private import NIOPosix
import Python
import Synchronization
import SystemPackage
import Testing

// MARK: - CallbackAccess

@PythonExportedModule("callback_access")
private enum CallbackAccess {
    @PythonFunction
    static func sum(_ first: Int, _ second: Int) -> Int {
        first + second
    }

    @PythonFunction
    static func members(_ date: Python::DateTime, counter: AccessCounter) async throws -> [Int] {
        let year = try date.year
        await Task.yield()

        try counter.$value { $0 + 1 }
        let parsed = try Python::Date.fromISOFormat("2024-02-29")
        return try [year, date.month, counter.value, parsed.day]
    }

    @PythonFunction
    static func inspect(
        _ python: Python::Context,
        _ date: Python::DateTime,
        counter: AccessCounter,
    ) async throws -> [Int] {
        let year = try date.year
        try counter.$value { $0 + 1 }
        await Task.yield()

        let month = try date.month
        try await checkContextAccess(python, year: year, month: month)
        return try [year, month, counter.value]
    }

    private static func checkContextAccess(
        _ python: Python::Context,
        year: Int,
        month: Int,
    ) async throws {
        try await python.set(year, forKey: "callback_year")
        let saved = try await python.get("callback_year", as: Int.self)
        try await python.remove("callback_year")

        let created = try Python::DateTime(year: year, month: month, day: 1, in: python)
        let path = try Python::Path("reports/today.txt", in: python)
        guard try path.name == "today.txt", try created.day == 1, saved == year else {
            throw Python::Failure(.valueError, message: "Unexpected native value.")
        }
    }
}

// MARK: CallbackAccess + Imported calls and cancellation

extension CallbackAccess {
    @PythonFunction("read_text")
    static func readText(_ path: AccessPath) async throws -> String {
        await Task.yield()
        return try await path.readText()
    }

    @PythonFunction("read_text_sync")
    static func readTextSynchronously(_ path: AccessPath) async throws -> String {
        await Task.yield()
        return try path.readTextSynchronously()
    }

    @PythonFunction
    static func spin(_ value: AccessRunner) async throws {
        await Task.yield()
        try value.spin()
    }

    @PythonFunction("spin_swift")
    static func spinSwift(_ python: Python::Context) throws {
        try started(python)
        while true {
            try Task.checkCancellation()
        }
    }

    @PythonFunction
    static func started(_ python: Python::Context) throws {
        let signal: AsyncStream<Void>.Continuation = try requireScope(
            python,
            message: "Missing test signal.",
        )
        signal.yield()
    }
}

// MARK: CallbackAccess + Retained values and expired callbacks

extension CallbackAccess {
    @PythonFunction("saved_year")
    static func savedYear(_ python: Python::Context) async throws -> Int {
        let date: Python::DateTime = try requireScope(python, message: "Missing date.")
        await Task.yield()
        return try date.year
    }

    @PythonFunction
    static func hold(_ python: Python::Context, _ descriptor: Int) async throws {
        let capture: RetainedCallback = try requireScope(python)
        await Task.yield()
        capture.state.withLock { $0 = (python, descriptor) }
    }

    @PythonFunction
    static func escape(_ python: Python::Context, _ date: Python::DateTime) async throws {
        let capture: EscapedCallback = try requireScope(python)
        capture.start { try date.year }
    }

    @PythonFunction
    static func expired(_ python: Python::Context) async throws -> Bool {
        let capture: EscapedCallback = try requireScope(python, message: "Missing escaped task.")
        return try await capture.isExpired()
    }

    @PythonFunction("escape_sync")
    static func escapeSynchronously(_ python: Python::Context) throws {
        let capture: EscapedCallback = try requireScope(python)
        capture.start { try Python::Date.today().year }
    }

    @PythonFunction
    static func nested(_ python: Python::Context) async throws -> Bool {
        let capture: EscapedCallback = try requireScope(python, message: "Missing nested session.")
        guard let other = capture.session else {
            throw Python::Failure(.valueError, message: "Missing nested session.")
        }
        _ = try await other.evaluate(
            "from callback_access import escape_sync; escape_sync()",
            scope: capture,
            in: python,
        )
        return try await expired(python)
    }

    private static func requireScope<Value>(
        _ context: Python::Context,
        message: String = "Missing test capture.",
    ) throws -> Value {
        guard let value = context.scope as? Value else {
            throw Python::Failure(.valueError, message: message)
        }
        return value
    }
}

// MARK: - AccessCounter

@PythonExportedClass("Counter", module: CallbackAccess.self)
private final class AccessCounter: Sendable {
    @PythonProperty
    var value: Int

    @PythonInit
    init(_ value: Int) throws {
        try $value(value)
    }
}

// MARK: - AccessPath

@PythonImportedClass(module: "pathlib", name: "Path")
private struct AccessPath {
    @PythonFunction("read_text")
    func readText() async throws -> String

    @PythonFunction("read_text")
    func readTextSynchronously() throws -> String
}

// MARK: - AccessRunner

@PythonImportedClass(module: "builtins", name: "object")
private struct AccessRunner {
    @PythonFunction
    func spin() throws
}

// MARK: - RetainedCallback

private final class RetainedCallback: Sendable {
    let state: Mutex<(context: Python::Context, descriptor: Int)?> = .init(nil)
}

// MARK: - EscapedCallback

private final class EscapedCallback: Sendable {
    let session: Python::Session?

    private let gate: ExecutionPause.Signal = AsyncStream.makeStream()
    private let task: Mutex<Task<Int, any Swift::Error>?> = .init(nil)

    init(session: Python::Session? = nil) {
        self.session = session
    }

    func start(_ operation: @escaping @Sendable () throws -> Int) {
        let task = Task {
            for await _ in self.gate.stream {}
            return try operation()
        }
        self.task.withLock { $0 = task }
    }

    func isExpired() async throws -> Bool {
        guard let pending = task.withLock({ $0 }) else {
            throw Python::Failure(.valueError, message: "Missing escaped task.")
        }

        gate.continuation.finish()
        do {
            _ = try await pending.value
            return false
        } catch let error as Python::Failure where error.kind == .closed {
            return true
        }
    }
}

private func callbackSession() async throws -> Python::Session {
    try await Python::Runtime().session(modules: [CallbackAccess.self])
}

private let counterSetup = """
from callback_access import Counter, inspect
from datetime import datetime, UTC

counter = Counter(7)
date = datetime(2026, 11, 11, tzinfo=UTC)
"""

@Test
func nativeMembersWorkAcrossSwiftCallbackSuspension() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    let result = try await session.evaluate("""
    \(counterSetup)
    from callback_access import members, sum

    assert await inspect(date, counter=counter) == [2026, 11, 8]
    assert counter.value == 8
    assert sum(20, 22) == 42
    assert await members(date, counter=counter) == [2026, 11, 9, 29]
    """)
    #expect(result.end == .finished)
}

@Test(.timeLimit(.minutes(1)))
func inheritedCallbackAccessExpiresWhenItsExportReturns() async throws {
    let capture = EscapedCallback()
    let session = try await callbackSession()
    defer { await session.close() }

    let result = try await session.evaluate(
        """
        from callback_access import escape, expired
        from datetime import datetime
        await escape(datetime(2026, 11, 11))
        assert await expired()
        """,
        scope: capture,
    )
    #expect(result.end == .finished)
}

@Test(.timeLimit(.minutes(1)))
func synchronousCallbacksCannotInheritAnotherSessionsExport() async throws {
    let runtime = try await Python::Runtime()
    let first = try await runtime.session(modules: [CallbackAccess.self])
    let second = try await runtime.session(modules: [CallbackAccess.self])
    defer {
        await first.close()
        await second.close()
    }
    let result = try await first.evaluate(
        "from callback_access import nested; assert await nested()",
        scope: EscapedCallback(session: second),
    )
    #expect(result.end == .finished)
}

@Test
func nativeCallbackMutationsRemainAfterFailure() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    _ = try await session.evaluate(counterSetup)
    let error = try await session.requireFailure(evaluating: """
    assert await inspect(date, counter=counter) == [2026, 11, 8]
    raise ValueError("state remains")
    """)
    #expect(error.kind == .exception(.valueError))

    let result = try await session.evaluate("""
    assert counter.value == 8
    assert await inspect(date, counter=counter) == [2026, 11, 9]
    """)
    #expect(result.end == .finished)
}

@Test(.timeLimit(.minutes(1)))
func concurrentImportedFileReadsPreserveTheEventLoop() async throws {
    try await withCallbackFile("callback.txt", contents: "callback contents") { session in
        let result = try await session.evaluate(
            """
            import asyncio
            from callback_access import read_text
            from pathlib import Path

            loop = asyncio.get_running_loop()
            limit = asyncio.Semaphore(3)

            class CallbackPath(Path):
                def read_text(self):
                    assert asyncio.get_running_loop() is loop
                    return super().read_text()

            async def read_one():
                async with limit:
                    return await read_text(CallbackPath(filename))

            values = await asyncio.gather(*(read_one() for _ in range(128)))
            assert values == ["callback contents"] * 128
            """,
            scope: "foreign callback",
        )
        #expect(result.end == .finished)
    }
}

private func withCallbackFile(
    _ name: String,
    contents: String,
    _ test: @Sendable (Python::Session) async throws -> Void,
) async throws {
    try await withTemporaryDirectory { directory in
        let file = directory.appending(name)
        try await contents.write(toFileAt: file)

        let session = try await callbackSession()
        defer { await session.close() }

        try await session.set(file.string, forKey: "filename")
        try await test(session)
    }
}

// MARK: - SerialCallerExecutor

private final class SerialCallerExecutor: TaskExecutor {
    private let loop: any EventLoop

    init(_ loop: any EventLoop) {
        self.loop = loop
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = unsafe asUnownedTaskExecutor()
        loop.execute {
            unsafe job.runSynchronously(on: executor)
        }
    }
}

private func evaluateWithSerialCaller(
    _ operation: @escaping @Sendable () async throws -> Python::Execution,
) async throws -> Python::Execution {
    try await MultiThreadedEventLoopGroup.withEventLoopGroup(numberOfThreads: 2) { group in
        let caller = SerialCallerExecutor(group.next())
        let pending = Task(executorPreference: caller, operation: operation)

        // The second loop can signal interruption even when the caller's thread is blocked.
        let watchdog = group.next().scheduleTask(in: .seconds(10)) { pending.cancel() }
        defer { watchdog.cancel() }

        return try await withTaskCancellationHandler {
            try await pending.value
        } onCancel: {
            pending.cancel()
        }
    }
}

@Test(.timeLimit(.minutes(1)))
func synchronousImportedFileAccessFinishesWithASerialCaller() async throws {
    try await withCallbackFile("serial.txt", contents: "contents") { session in
        let result = try await evaluateWithSerialCaller {
            try await session.evaluate(
                """
                from callback_access import read_text_sync
                from pathlib import Path
                assert await read_text_sync(Path(filename)) == 'contents'
                """,
                scope: "serial caller",
            )
        }
        #expect(result.end == .finished)
        try await expectStdout("42\n", from: "6 * 7", in: session)
    }
}

@Test(.timeLimit(.minutes(1)))
func synchronousImportedMethodsCanReenterAsyncSwiftExports() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    try await session.initialize()

    let result = try await evaluateWithSerialCaller {
        try await session.evaluate("""
        import asyncio
        from callback_access import spin

        returned = []

        class Runner:
            def __init__(self, depth):
                self.depth = depth

            def spin(self):
                if self.depth:
                    asyncio.run(spin(Runner(self.depth - 1)))
                returned.append(self.depth)

        await spin(Runner(3))
        assert returned == [0, 1, 2, 3]
        """)
    }
    #expect(result.end == .finished)
}

@Test(.timeLimit(.minutes(1)))
func interruptionReachesEveryAttachedThread() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    try await interruptCallback(
        """
        import asyncio
        from callback_access import spin, started

        class Runner:
            def spin(self):
                started()
                while True:
                    pass

        await asyncio.gather(spin(Runner()), spin(Runner()))
        """,
        in: session,
        signals: 2,
    )

    let next = try await session.evaluate("assert 'Runner' in globals()")
    #expect(next.end == .finished)
}

@Test(.timeLimit(.minutes(1)))
func synchronousSwiftExportsUseTaskCancellation() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    try await interruptCallback("from callback_access import spin_swift; spin_swift()", in: session)
    try await expectStdout("42\n", from: "6 * 7", in: session)
}

private func interruptCallback(
    _ source: String,
    in session: Python::Session,
    signals: Int = 1,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    let ready = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(signals))
    try await session.initialize()

    let result = try await runUntilInterrupted(
        whenReady: ready,
        signals: signals,
        sourceLocation: sourceLocation,
    ) {
        try await session.evaluate(source, scope: ready.continuation)
    }
    #expect(result.end == .stopped, sourceLocation: sourceLocation)
}

@Test
func nativeCallbackRejectsReferencesFromAnExpiredGeneration() async throws {
    let session = try await callbackSession()
    defer { await session.close() }

    _ = try await session.evaluate("from datetime import datetime; date = datetime(2026, 11, 11)")
    let date = try await session.get("date", as: Python::DateTime.self)
    _ = try await session.evaluate(
        "from callback_access import saved_year; assert await saved_year() == 2026",
        scope: date,
    )

    try await session.reset()
    let result = try await session.evaluate(
        """
        from callback_access import saved_year
        from unittest import TestCase

        with TestCase().assertRaises(ReferenceError):
            await saved_year()
        """,
        scope: date,
    )
    #expect(result.end == .finished)

    await session.close()
    #expect(throws: Python::Failure.self) { try date.year }
}

@Test
func nativeCallbackStreamsCloseEvenWhenItsContextIsRetained() async throws {
    try await withTemporaryDirectory { directory in
        let output = directory.appending("stdout.txt")
        let writer = try openTestOutput(at: output)
        defer { try? writer.close() }
        let capture = RetainedCallback()
        let session = try await callbackSession()
        defer { await session.close() }

        _ = try await session.evaluate(
            """
            import sys
            from callback_access import hold, spin

            class Writer:
                def spin(self):
                    print("native output")

            await hold(sys.stdout.fileno())
            await spin(Writer())
            """,
            scope: capture,
            io: .init(stdout: writer),
        )
        let retained = try #require(capture.state.withLock { $0 })
        #expect(retained.context.scope == nil)

        let descriptor = FileDescriptor(rawValue: Int32(retained.descriptor))
        try expectDescriptorReleased(descriptor, for: output)
        #expect(try await readText(at: output) == "native output\n")
    }
}

private func expectDescriptorReleased(
    _ descriptor: FileDescriptor,
    for path: FilePath,
    sourceLocation: SourceLocation = #_sourceLocation,
) throws {
    let outputInfo = try path.stat()
    do {
        // Parallel tests can reuse a closed descriptor number for a different file.
        let current = try descriptor.stat()
        let reused = current.deviceID != outputInfo.deviceID || current.inode != outputInfo.inode
        #expect(reused, sourceLocation: sourceLocation)
    } catch {
        #expect(error == .badFileDescriptor, sourceLocation: sourceLocation)
    }
}
