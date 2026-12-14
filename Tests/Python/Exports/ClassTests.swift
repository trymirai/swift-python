//
//  Created by Anton Spivak
//

import Python
import Synchronization
import Testing

// MARK: - CounterModule

@PythonExportedModule("counter_base")
private enum CounterModule {}

// MARK: - LabeledCounterModule

@PythonExportedModule("counter_child")
private enum LabeledCounterModule {
    @PythonFunction
    static func echo(_ value: Counter) -> Counter {
        value
    }

    @PythonFunction
    static func echoList(_ values: [Counter]) -> [Counter] {
        values
    }
}

// MARK: - CounterLifetime

private enum CounterLifetime {
    static let instanceCount: Mutex = .init(0)
}

// MARK: - Counter

@PythonExportedClass("Counter", module: CounterModule.self)
private class Counter {
    private var secret = 0

    @PythonProperty
    var value: Int

    @PythonProperty("readOnlyValue", access: .readOnly)
    var `default`: Int

    @PythonProperty
    var callback: Python::Reference?

    @PythonProperty
    var next: Counter?

    @PythonProperty
    private var cached: Counter?

    @PythonInit
    init(_ value: Int = 0, linkToSelf: Bool = false, in context: Python::Context) throws {
        CounterLifetime.instanceCount.withLock { $0 += 1 }

        try self.$value(value)
        try self.$default(7)

        if linkToSelf {
            try self.$next(self)

            // The construction scope keeps the self-linked wrapper alive during collection.
            _ = try context.import(module: "gc")(methodNamed: "collect")()
        }

        guard value >= 0 else {
            throw Python::Failure(.valueError, message: "negative")
        }
    }

    deinit {
        CounterLifetime.instanceCount.withLock { $0 -= 1 }
    }

    @PythonFunction
    func increment(_ amount: Int = 1) throws -> Int {
        secret += 1
        try self.$value { $0 + amount }
        return try self.value
    }

    @PythonFunction
    func myself() -> Counter {
        self
    }

    @PythonFunction
    func describe() -> String {
        "base"
    }

    @PythonFunction
    func invoke(_ context: Python::Context) throws -> Int {
        guard let reference = try self.callback else {
            return -1
        }
        let function = try context.object(reference)
        return try function().decode()
    }

    @PythonFunction
    func cache(_ value: Counter) throws {
        try self.$cached(value)
    }

    @PythonFunction
    func recall() throws -> Counter? {
        try self.cached
    }
}

// A legacy export can decide access at runtime even when Swift exposes a setter.
private let prohibitsWrites = true

extension Counter {
    @PythonFunction
    func extended(_ amount: Int) throws -> Int {
        try value + amount
    }

    @PythonProperty(isReadOnly: prohibitsWrites)
    var protectedValue: Int {
        get {
            secret
        }
        set {
            secret = newValue
        }
    }

    @PythonProperty
    var doubled: Int {
        get {
            secret * 2
        }
        set {
            secret = newValue / 2
        }
    }
}

// MARK: - LabeledCounter

@PythonExportedClass("Labeled", module: LabeledCounterModule.self)
private final class LabeledCounter: Counter {
    @PythonProperty
    let label: String

    @PythonInit
    init(_ value: Int, label: String = "label", in context: Python::Context) throws {
        self.label = label
        try super.init(value, in: context)
    }

    override func describe() -> String {
        "child:" + label
    }
}

// MARK: - ExistingCounter

@PythonExportedClass(module: LabeledCounterModule.self)
private final class ExistingCounter: Counter {}

// MARK: - ExistingInstance

@PythonExportedClass(module: LabeledCounterModule.self)
private final class ExistingInstance: Sendable {
    @PythonProperty
    var note: String?

    @PythonProperty
    let number = 42

    @PythonFunction
    func asynchronous(_ context: Python::Context) async -> Int {
        await Task.yield()
        return number + (context.scope as? Int ?? 0)
    }
}

@Test
func exportedClassHelpAndConstructorSignatures() async throws {
    try await evaluateInFreshSession(
        """
        from counter_base import Counter
        from counter_child import Labeled, ExistingCounter, ExistingInstance
        from contextlib import redirect_stdout
        from inspect import Parameter, Signature, getmro, signature
        from io import StringIO

        parameters = signature(Counter).parameters
        assert list(parameters) == ['value', 'linkToSelf']
        assert parameters['value'].annotation == 'int'
        assert parameters['value'].default is not Parameter.empty
        assert signature(Counter).return_annotation is Signature.empty

        parameters = signature(Labeled).parameters
        assert list(parameters) == ['value', 'label']
        assert parameters['value'].default is Parameter.empty
        assert parameters['label'].default is not Parameter.empty
        assert getmro(Counter) == (Counter, object)
        assert getmro(Labeled) == (Labeled, Counter, object)

        def check_returned_only(cls):
            variadic = (Parameter.VAR_POSITIONAL, Parameter.VAR_KEYWORD)
            assert all(p.kind in variadic for p in signature(cls).parameters.values())
            try:
                cls(1)
            except TypeError:
                pass
            else:
                raise AssertionError('A returned-only class accepted construction')

        def check_help(cls):
            assert cls.__new__.__module__ == cls.__module__
            assert cls.__new__.__qualname__ == f'{cls.__name__}.__new__'
            with redirect_stdout(StringIO()) as output:
                help(cls)
            text = output.getvalue()
            assert '_swift_python_runtime' not in text
            assert '_SwiftObject' not in text
            assert 'NativeClasses' not in text and 'initialize(' not in text

        for cls in (ExistingCounter, ExistingInstance):
            check_returned_only(cls)

        for cls in (Counter, Labeled, ExistingCounter, ExistingInstance):
            check_help(cls)
        """,
        modules: [LabeledCounterModule.self],
    )
}

@Test
func exportedClassInheritanceAndGarbageCollection() async throws {
    // Registering the subclass must also expose its base class in counter_base.
    let session = try await Python::Runtime().session(modules: [LabeledCounterModule.self])
    defer { await session.close() }

    try await checkInheritedClass(in: session)
    try await checkExportedAnnotations(in: session)
    try await checkSelfLinkedCounter(in: session)
    try await checkRejectedClassOperations(in: session)
    try await checkClassLifetimes(in: session)
}

private func checkInheritedClass(in session: Python::Session) async throws {
    _ = try await session.evaluate("""
    from counter_base import Counter
    from counter_child import Labeled, echo, echoList, ExistingInstance
    import gc, weakref

    x = Labeled(40, label='x')
    assert isinstance(x, Counter)
    assert x.value == 40 and x.label == 'x'
    assert x.increment(2) == 42
    assert x.extended(1) == 43
    assert x.describe() == 'child:x'

    assert x.myself() is x and echo(x) is x
    assert echoList([x, x]) == [x, x] and echoList([x])[0] is x

    x.doubled = 20
    assert x.doubled == 20
    assert Counter.protectedValue.fset is None
    assert x.protectedValue == 10

    x.value = 10
    x.__init__(999, label='changed')
    assert x.value == 10 and x.label == 'x'
    assert x.readOnlyValue == 7
    assert not hasattr(x, 'secret')
    """)
}

private func checkExportedAnnotations(in session: Python::Session) async throws {
    _ = try await session.evaluate("""
    import inspect, typing

    assert list(inspect.signature(Counter.increment).parameters) == ['self', 'amount']
    assert inspect.signature(echo).return_annotation == 'counter_base.Counter'
    assert typing.get_type_hints(echo) == {'value': Counter, 'return': Counter}
    assert typing.get_type_hints(echoList)['return'] == list[Counter]
    assert typing.get_type_hints(Counter.recall)['return'] == Counter | None
    assert typing.get_type_hints(Counter.next.fget)['return'] == Counter | None
    assert Counter.next.__doc__.startswith('counter_base.Counter | None')
    """)
}

private func checkSelfLinkedCounter(in session: Python::Session) async throws {
    _ = try await session.evaluate("""
    linked = Counter(12, True)
    assert linked.value == 12 and linked.next is linked
    dead_linked = weakref.ref(linked)
    del linked
    gc.collect()
    assert dead_linked() is None
    """)
}

private func checkRejectedClassOperations(in session: Python::Session) async throws {
    _ = try await session.evaluate("""
    rejected = [
        (AttributeError, lambda: setattr(x, 'readOnlyValue', 8)),
        (AttributeError, lambda: setattr(x, 'protectedValue', 22)),
        (AttributeError, lambda: setattr(x, 'other', 1)),

        (TypeError, lambda: setattr(Counter, 'extra', 1)),
        (TypeError, lambda: ExistingInstance()),
        (ValueError, lambda: Counter(-1, True)),
        (TypeError, lambda: Counter('bad')),
        (TypeError, lambda: x.increment(None)),
        (TypeError, lambda: echoList([object()])),
    ]
    for expected_error, action in rejected:
        try:
            action()
        except expected_error:
            pass
        else:
            raise AssertionError(f"Expected {expected_error.__name__}")

    try:
        class PythonChild(Counter):
            pass
    except TypeError:
        pass
    else:
        raise AssertionError("Expected Python subclasses of Counter to be rejected")
    """)
}

private func checkClassLifetimes(in session: Python::Session) async throws {
    _ = try await session.evaluate("""
    assert x.callback is None and x.invoke() == -1
    assert x.next is None and x.recall() is None

    x.next = x
    x.cache(x)
    x.callback = lambda captured=x: captured.value + 1
    assert x.next is x and x.recall() is x
    assert not hasattr(x, 'cached')
    assert x.invoke() == 11

    dead = weakref.ref(x)
    try:
        x.next = object()
    except TypeError:
        assert x.next is x
    else:
        raise AssertionError("Expected a Counter")
    """)

    try await checkManagedPythonCounter(in: session)
    _ = try await session.evaluate("gc.collect(); assert dead() is None")
    #expect(CounterLifetime.instanceCount.withLock { $0 } == 0)

    try await checkManagedSwiftCounter(in: session)
    _ = try await session.evaluate("gc.collect()")
    #expect(CounterLifetime.instanceCount.withLock { $0 } == 0)
}

private func checkManagedPythonCounter(in session: Python::Session) async throws {
    let managed = try await session.enqueue { context in
        try Python::Managed(context.get("x", as: Counter.self))
    }
    _ = try await session.evaluate("del x; gc.collect(); assert dead() is not None")

    let value = try await managed { counter in
        #expect(try counter.next === counter)
        try counter.$next(nil)
        #expect(try counter.next == nil)
        try counter.$next(counter)

        #expect(throws: CancellationError.self) {
            try counter.$value { _ in throw CancellationError() }
        }
        #expect(try counter.value == 10)
        return try counter.increment(2)
    }
    #expect(value == 12)
}

private func checkManagedSwiftCounter(in session: Python::Session) async throws {
    let managed = try await session.enqueue { context in
        let counter = try Counter(40, linkToSelf: true, in: context)
        #expect(try counter.value == 40)
        #expect(try counter.next === counter)
        return try Python::Managed(counter)
    }

    let value = try await managed { counter in
        #expect(try counter.next === counter)
        return try counter.increment(2)
    }
    #expect(value == 42)
}

@Test
func classIdentityAndSessionGenerations() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session(modules: [LabeledCounterModule.self])
    let other = try await runtime.session(modules: [LabeledCounterModule.self])
    defer {
        await session.close()
        await other.close()
    }

    let peer = ExistingInstance()
    try await checkWrapperLifetime(of: peer, in: session)
    await #expect(throws: (any Swift::Error).self) { try await other.set(peer, forKey: "peer") }

    let managed = try await session.enqueue { _ in try Python::Managed(peer) }
    _ = try await session.evaluate("assert await peer.asynchronous() == 43", scope: 1)
    _ = try await session.evaluate("assert await peer.asynchronous() == 42")

    try await session.set(42, forKey: "value")
    let value: Int = try await managed { peer in
        await Task.yield()
        #expect(peer.number == 42)
        return try await session.get("value")
    }
    #expect(value == 42)

    try await session.reset()
    await #expect(throws: Python::Failure.self) { try await session.set(peer, forKey: "peer") }
    await #expect(throws: Python::Failure.self) { try await managed { $0.number } }
}

private func checkWrapperLifetime(
    of peer: ExistingInstance,
    in session: Python::Session,
) async throws {
    try await session.set(peer, forKey: "peer")
    let decoded = try await session.get("peer", as: ExistingInstance.self)
    #expect(decoded === peer)

    _ = try await session.evaluate(
        "import weakref; dead_peer = weakref.ref(peer); peer.note = 'old'",
    )
    try await session.remove("peer")
    _ = try await session.evaluate("import gc; gc.collect(); assert dead_peer() is None")

    // The Swift instance survives collection of the original Python wrapper.
    try await session.set(peer, forKey: "peer")
    _ = try await session.evaluate("assert peer.note is None and peer.number == 42")
}

// MARK: - ReferenceModule

@PythonExportedModule("reference_fixture")
private enum ReferenceModule {}

// MARK: - ReferencePeer

@PythonExportedClass("Peer", module: ReferenceModule.self)
private final class ReferencePeer {
    @PythonProperty
    let value: Int

    private var peer: ReferencePeer?
    private var reference: Python::Reference?

    @PythonInit
    init(_ value: Int = 0) {
        self.value = value
    }

    @PythonFunction
    func retain(_ peer: ReferencePeer) {
        self.peer = peer
    }

    @PythonFunction
    func recall() -> ReferencePeer? {
        peer
    }

    @PythonFunction
    func remember(_ reference: Python::Reference) {
        self.reference = reference
    }

    @PythonFunction
    func remembered() -> Python::Reference? {
        reference
    }
}

@Test(.timeLimit(.minutes(3)))
func failedEvaluationKeepsPythonAndSwiftObjects() async throws {
    let session = try await Python::Runtime().session(modules: [ReferenceModule.self])
    defer { await session.close() }

    try await prepareReferences(in: session)
    let error = try await expectPythonFailure(.exception(.valueError)) {
        _ = try await session.evaluate(
            """
            del child
            replacement = holder.recall()
            assert replacement.value == 17

            nested.extend([2, 3])
            values.append(4)
            holder.remember(values)
            print("diagnostic")
            raise ValueError("reference fixture")
            """,
            filename: "r2",
        )
    }

    let traceback = try #require(error.traceback)
    #expect(traceback.contains("reference fixture"))
    #expect(traceback.contains("r2"))
    #expect(error.output?.stdout == "diagnostic\n")

    try await checkRetainedReferences(in: session)
}

private func prepareReferences(in session: Python::Session) async throws {
    let prepared = try await session.evaluate("""
    from reference_fixture import Peer

    holder = Peer()
    child = Peer(17)
    holder.retain(child)

    values = [{"nested": [1]}]
    holder.remember(values)
    alias = values
    nested = values[0]["nested"]
    """)
    #expect(prepared.end == .finished)
}

private func checkRetainedReferences(in session: Python::Session) async throws {
    let retained = try await session.evaluate("""
    assert 'child' not in globals()
    assert holder.recall() is replacement and replacement.value == 17
    assert alias is values and nested is values[0]["nested"]
    assert values == [{"nested": [1, 2, 3]}, 4]
    assert holder.remembered() is values
    """)
    #expect(retained.end == .finished)
}

// MARK: - PublicationError

private enum PublicationError: Swift::Error, Equatable {
    case failed
}

@Test(.timeLimit(.minutes(3)))
func failedPublicationKeepsAnotherInterpreterAlive() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session()
    let other = try await runtime.session()
    defer {
        await session.close()
        await other.close()
    }

    try await session.initialize()

    await #expect(throws: PublicationError.failed) {
        try await session.evaluate(
            """
            import threading
            speculative_thread = threading.Thread()
            """,
            committing: { _ in
                // Publication can initialize another interpreter without changing this session.
                try await other.initialize()
                throw PublicationError.failed
            },
        )
    }

    try await expectStdout("True\n", from: "'speculative_thread' in globals()", in: session)

    await session.close()
    try await expectStdout("42\n", from: "6 * 7", in: other)
}

@Test(.timeLimit(.minutes(3)))
func evaluationWaitsForHostPublication() async throws {
    let python = try await Python::Runtime()
    let session = try await python.session(.source("values = [1]"))
    defer { await session.close() }

    await #expect(throws: PublicationError.failed) {
        try await session.evaluate(
            "values.append(2)",
            committing: { commit in
                try commit.seal()
                throw PublicationError.failed
            },
        )
    }

    let cancelled = try await cancelDuringPublication(in: session, afterSealing: false)
    #expect(cancelled.end == .stopped)

    try await checkDeadlineDuringPublication(in: session)
    #expect(try await session.evaluate("assert values == [1, 2, 3, 5]").end == .finished)

    let committed = try await cancelDuringPublication(in: session, afterSealing: true)
    #expect(committed.end == .finished)
    #expect(committed.output.stdout == "ready\n")
    #expect(try await session.evaluate("assert values == [1, 2, 3, 5, 4]").end == .finished)
}

private func checkDeadlineDuringPublication(in session: Python::Session) async throws {
    let entered = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let cancelledPublication = Mutex(false)

    let expired = try await runUntilInterrupted(whenReady: entered, delay: .milliseconds(500)) {
        try await session.evaluate(
            "values.append(5)",
            committing: { commit in
                entered.continuation.yield(())
                defer { cancelledPublication.withLock { $0 = Task.isCancelled } }
                try await Task.sleep(for: .seconds(1))
                try commit.seal()
            },
        )
    }
    #expect(cancelledPublication.withLock { $0 })
    #expect(expired.end == .stopped)
}

private func cancelDuringPublication(
    in session: Python::Session,
    afterSealing: Bool,
) async throws -> Python::Execution {
    let pause = ExecutionPause()
    let source = afterSealing ? "values.append(4); print('ready')" : "values.append(3)"
    let evaluation = try await pause.runUntilPaused {
        try await session.evaluate(source, committing: { commit in
            if afterSealing {
                try commit.seal()
                await pause.suspend()
            } else {
                await pause.suspend()
                try commit.seal()
            }
        })
    }

    evaluation.cancel()
    pause.resume()

    return try await evaluation.value
}
