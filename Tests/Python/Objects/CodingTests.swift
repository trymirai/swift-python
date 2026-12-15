//
//  Created by Anton Spivak
//

import Python
import Synchronization
import Testing

// MARK: - CodingPoint

private struct CodingPoint: Python::Encodable, Python::Decodable, Sendable, Equatable {
    let x: Int
    let labels: [String]

    init(x: Int, labels: [String]) {
        self.x = x
        self.labels = labels
    }

    init(from decoder: borrowing Python::Decoder, in _: borrowing Python::Context) throws {
        x = try decoder.decode(Int.self, forKey: "x")
        labels = try decoder.decode([String].self, forKey: "labels")
    }

    func encode(to encoder: inout Python::Encoder) throws {
        try encoder.encode(x, forKey: "x")
        try encoder.encode(labels, forKey: "labels")
    }
}

// MARK: - CodingPacket

private struct CodingPacket: ~Copyable, Sendable, Python::Encodable, Python::Decodable {
    let count: Int

    init(count: Int) {
        self.count = count
    }

    init(from decoder: borrowing Python::Decoder, in _: borrowing Python::Context) throws {
        count = try decoder.decode()
    }

    func encode(to encoder: inout Python::Encoder) throws {
        try encoder.encode(count)
    }
}

// MARK: - Value and container decoding

@Test
func typedRecordsAndOptionalsRoundTripThroughTheNamespace() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    let point = CodingPoint(x: 42, labels: ["hello", "Привет\0🐍"])
    try await session.set(point, forKey: "point")
    try await session.set(Int?.none, forKey: "nothing")
    _ = try await session.evaluate("""
    assert point["x"] == 42
    assert nothing is None
    """)

    #expect(try await session.get("point", as: CodingPoint.self) == point)
    #expect(try await session.get("nothing", as: Int?.self) == nil)

    try await session.enqueue { context in
        let record = try context.object("point")
        try record.set(43, forKey: "x")
        let value: Int = try record.value(forKey: "x").decode()
        #expect(value == 43)

        let array = try context.encode([1, 2])
        try array.set(42, at: 1)
        let element = try array.value(at: 1)
        try array.remove(1)
        #expect(try element.decode(as: Int.self) == 42)
    }
}

@Test
func integersRoundTripAtTheirWidthAndRejectOverflow() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    try await session.set(UInt64.max, forKey: "maximum")
    try await session.set(UInt128.max, forKey: "wide_maximum")
    _ = try await session.evaluate("""
    assert maximum == 2**64 - 1
    assert wide_maximum == 2**128 - 1

    class WideInt(int):
        def __str__(self):
            return "0"

    wide_subclass = WideInt(2**127 + 42)
    """)

    #expect(try await session.get("maximum", as: UInt64.self) == .max)
    #expect(try await session.get("wide_maximum", as: UInt128.self) == .max)

    try await session.expectRejection("maximum", as: Int8.self, .overflowError)

    let wide = try await session.get("wide_subclass", as: UInt128.self)
    #expect(wide == (UInt128(1) << 127) + 42)
    try await session.expectRejection("wide_subclass", as: UInt64.self, .overflowError)
}

@Test
func indexedDecodingPreservesPythonLookupSemantics() async throws {
    let session = try await Python::Runtime().session(.source("""
    pair = (10, 20)
    mapping = {0: 42}

    class Alternate(list):
        def __getitem__(self, key):
            return 100 + key

    subclass = Alternate()
    """))
    defer { await session.close() }

    try await session.enqueue { py in
        let pair = try py.object("pair")
        let mapping = try py.object("mapping")
        let subclass = try py.object("subclass")

        #expect(try pair.value(at: -1).decode(as: Int.self) == 20)
        #expect(try mapping.value(at: 0).decode(as: Int.self) == 42)
        #expect(try subclass.value(at: 3).decode(as: Int.self) == 103)
    }
}

@Test
func arrayDecodingChecksIntegerTypesAndBounds() async throws {
    let session = try await Python::Runtime().session(.source("""
    nested = [[1, 2], (3, 4)]
    exact = (-1, 0, 42)

    invalid = [True]
    overflow = [256]
    huge = [2**100]
    """))
    defer { await session.close() }

    #expect(try await session.get("nested", as: [[Int]].self) == [[1, 2], [3, 4]])
    #expect(try await session.get("exact", as: [Int].self) == [-1, 0, 42])

    try await session.expectRejection("invalid", as: [Int].self, .typeError)
    try await session.expectRejection("invalid", as: [UInt8].self, .typeError)
    try await session.expectRejection("huge", as: [Int].self, .overflowError)
    try await session.expectRejection("overflow", as: [UInt8].self, .overflowError)
}

@Test
func valueDecodingAcceptsDeepTreesAndSharedChildrenButRejectsCycles() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    _ = try await session.evaluate("""
    root = 42
    for _ in range(100):
        root = [root]
    shared = {"left": root, "right": root}

    recursive = {}
    recursive["self"] = recursive
    """)

    let value: Python::Value = try await session.get("shared")
    try await session.set(value, forKey: "copy")
    _ = try await session.evaluate("assert shared == copy")

    try await session.expectRejection("recursive", as: Python::Value.self, .valueError)
}

@Test
func moveOnlyValuesCanCrossTheSessionQueue() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    try await session.set(CodingPoint(x: 42, labels: []), forKey: "point")

    let packet = try await session.enqueue { context in
        let point = try context.get("point", as: CodingPoint.self)
        try context.set(point.x + 1, forKey: "count")
        return CodingPacket(count: try context.get("count"))
    }
    #expect(try await session.get("count", as: Int.self) == 43)
    #expect(packet.count == 43)

    try await session.set(CodingPacket(count: 42), forKey: "packet")
    let decoded = try await session.get("packet", as: CodingPacket.self)
    #expect(decoded.count == 42)

    let optionalPacket = try await session.get("packet", as: CodingPacket?.self)
    if let optionalPacket {
        #expect(optionalPacket.count == 42)
    } else {
        Issue.record("Expected a packet when decoding a non-nil optional.")
    }
}

@Test
func attributesSupportNULAndModuleNamesRejectIt() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    _ = try await session.evaluate(#"""
    class Named:
        pass

    named = Named()
    named.value = 7
    setattr(named, "value\x00tail", 42)
    """#)

    try await session.enqueue { context in
        let named = try context.object("named")
        #expect(try named.value(forAttribute: "value\0tail").decode(as: Int.self) == 42)
        try named.set(43, forAttribute: "value\0tail")
        #expect(try named.value(forAttribute: "value\0tail").decode(as: Int.self) == 43)

        try expectPythonFailure(.exception(.valueError)) {
            _ = try context.import(module: "sys\0tail")
        }
    }
}

@Test
func dictionaryKeyCollisionsThrow() async throws {
    let source = #"data = {'\u00e9': None, 'e\u0301': 2}"#
    let session = try await Python::Runtime().session(.source(source))
    defer { await session.close() }

    try await session.expectRejection("data", as: [String: Int?].self, .valueError)
    try await session.expectRejection("data", as: Python::Value.self, .valueError)
}

// MARK: - RecoveringEncoding

private struct RecoveringEncoding: Python::Encodable {
    let tuple: Python::Reference

    func encode(to encoder: inout Python::Encoder) throws {
        try tuple.encode(to: &encoder)
        try expectPythonFailure(.exception(.typeError)) {
            try encoder.encode(12, at: 0)
        }
        try encoder.encode(42)
    }
}

@Test
func encoderCanRecoverFromAnInvalidContainerShape() async throws {
    let session = try await Python::Runtime().session(.source("pair = (0, 1)"))
    defer { await session.close() }

    try await session.enqueue { context in
        let tuple = try context.object("pair").decode(as: Python::Reference.self)
        try context.set(RecoveringEncoding(tuple: tuple), forKey: "result")
        #expect(try context.get("result", as: Int.self) == 42)
    }
}

// MARK: - Names and reference lifetimes

@Test
func typedNamesFollowTheSessionLifecycle() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    try await session.set(1, forKey: "removed")
    try await session.set(2, forKey: "until_reset")

    try await session.remove("removed")
    try await session.expectRejection("removed", as: Int.self, .nameError)

    try await session.reset()
    try await session.expectRejection("until_reset", as: Int.self, .nameError)

    await session.close()
    await #expect(throws: Python::Failure.self) {
        try await session.set(3, forKey: "closed")
    }
}

@Test
func aSnapshotAndALiveReferenceSurviveDifferentLifetimes() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    try await session.set([1], forKey: "items")
    let snapshot: [Int] = try await session.get("items")
    let reference: Python::Reference = try await session.get("items")
    _ = try await session.evaluate("items.append(2)")

    let live = try await session.enqueue { py in
        try py.object(reference).decode(as: [Int].self)
    }
    #expect(snapshot == [1])
    #expect(live == [1, 2])

    try await session.reset()
    await #expect(throws: (any Swift::Error).self) {
        try await session.set(reference, forKey: "expired")
    }
    try await session.set(snapshot, forKey: "restored")
    #expect(try await session.get("restored", as: [Int].self) == [1])
}

@Test
func referenceUsesTheScopeOfTheCurrentCall() async throws {
    let session = try await Python::Runtime().session()
    defer { await session.close() }

    let constructor = try await session.enqueue(scope: "1") { python in
        try python.import(module: "builtins")
            .value(forAttribute: "int")
            .decode(as: Python::Reference.self)
    }
    let number = try await session.enqueue(scope: "42") { _ in
        try constructor { type, python in
            let source = try #require(python.scope as? String)
            return try type(source).decode(as: Int.self)
        }
    }
    #expect(number == 42)

    try await session.reset()
    try await expectPythonFailure(.exception(.referenceError)) {
        try await session.enqueue { _ in
            try constructor { _, _ in
                _ = Issue.record("An expired reference ran its closure")
            }
        }
    }
}

@Test
func pythonReferencesAreInterpreterBound() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session()
    let other = try await runtime.session()
    defer {
        await session.close()
        await other.close()
    }

    _ = try await session.evaluate("""
    import weakref

    class Thing:
        pass

    thing = Thing()
    weak = weakref.ref(thing)
    """)

    let weak = try await session.enqueue { context in
        let object = try context.object("thing")
        return try Python::WeakReference(object, in: context)
    }

    func isAlive() async throws -> Bool {
        try await session.enqueue { context in
            let value = try context.object(weak)
            return value != nil
        }
    }

    func checkStrongReference() async throws {
        let root = try await session.enqueue { context in
            try context.object("thing").decode(as: Python::Reference.self)
        }
        try await session.set(root, forKey: "alias")
        _ = try await session.evaluate("assert thing is alias")

        try await session.remove("thing")
        try await session.remove("alias")
        #expect(try await isAlive())

        await #expect(throws: (any Swift::Error).self) {
            try await other.set(root, forKey: "x")
        }
    }

    // Collection must run after the last strong Swift reference leaves scope.
    try await checkStrongReference()

    _ = try await session.evaluate("import gc; gc.collect(); assert weak() is None")
    #expect(try await !isAlive())

    let previous: Python::Reference = try await session.get("weak")
    try await session.reset()
    try await expectPythonFailure(.exception(.referenceError)) {
        try await session.set(previous, forKey: "old")
    }
}

@Test(.timeLimit(.minutes(1)))
func asynchronousContextOperationsUseSeparateQueueTurns() async throws {
    let starts = Mutex(0)
    let initialize = Python::ModuleDefinition.Function("initialize", synchronous: { _ in
        starts.withLock { $0 += 1 }
        return .none
    })

    let session = try await Python::Runtime().session(
        .source("import startup_probe; startup_probe.initialize()"),
        moduleDefinitions: [.init("startup_probe", functions: [initialize])],
    )
    defer { await session.close() }

    try await session.set(42, forKey: "answer")
    let value: Int = try await session.get("answer")
    try await session.remove("answer")
    #expect(value == 42)

    try await checkResetBetweenWrites(in: session, starts: starts)
}

private func checkResetBetweenWrites(
    in session: Python::Session,
    starts: borrowing Mutex<Int>,
) async throws {
    let previous = try await session.enqueue { py in
        try py.import(module: "builtins")
            .value(forAttribute: "len")
            .decode(as: Python::Reference.self)
    }

    let pause = ExecutionPause()
    let pending = try await pause.runUntilPaused {
        try await session.set(1, forKey: "old")
        await pause.suspend()
        try await session.set(2, forKey: "old")
    }
    defer { pending.cancel() }

    let old: Int = try await session.get("old")
    #expect(old == 1)

    // Reset invalidates references immediately. Startup waits for the next write.
    try await session.reset()
    try await expectPythonFailure(.exception(.referenceError)) {
        _ = try await session.call(previous, arguments: ["abc"], as: Int.self)
    }
    #expect(starts.withLock { $0 } == 1)

    pause.resume()
    try await pending.value

    #expect(try await session.get("old", as: Int.self) == 2)
    #expect(starts.withLock { $0 } == 2)
}

// MARK: - Typed exports

@Test
func typedExportedFunctions() async throws {
    let session = try await Python::Runtime().session(moduleDefinitions: [makeTypedModule()])
    defer { await session.close() }

    _ = try await session.evaluate("""
    import typed

    assert typed.next() == 1
    assert typed.next() == 2
    assert typed.next(value=40) == 40

    assert await typed.point({'x': 41, 'labels': ['a']}) == {'x': 42, 'labels': ['a']}

    typed.injected(42)
    assert injected_value == 42
    """)
}

private func makeTypedModule() -> Python::ModuleDefinition {
    Python::ModuleDefinition("typed", functions: [
        makeNextFunction(),
        makePointFunction(),
        makeInjectedFunction(),
    ])
}

private func makeNextFunction() -> Python::ModuleDefinition.Function {
    let defaults = Mutex(0)

    @Sendable
    func nextDefault() -> Int {
        defaults.withLock { value in
            value += 1
            return value
        }
    }

    return Python::ModuleDefinition.Function(
        "next",
        parameters: [.init("value", as: Int.self, hasDefaultValue: true)],
        call: { arguments, _, encoder in
            try arguments.withArgument(
                Int.self,
                parameter: 0,
                default: nextDefault,
                { value in try encoder.encode(value) },
            )
        },
    )
}

private func makePointFunction() -> Python::ModuleDefinition.Function {
    .init(
        "point",
        parameters: [.init("value", as: CodingPoint.self)],
        start: { arguments, _ in
            let value = try arguments.get(0, as: CodingPoint.self)
            return Python::ModuleDefinition.Function.makeOperation {
                await Task.yield()
                return CodingPoint(x: value.x + 1, labels: value.labels)
            }
        },
    )
}

private func makeInjectedFunction() -> Python::ModuleDefinition.Function {
    .init(
        "injected",
        parameters: [
            .init("context", as: Python::Context.self),
            .init("value", as: Int.self),
        ],
        call: { arguments, context, encoder in
            let value = try arguments.get(0, as: Int.self)
            try context.set(value, forKey: "injected_value")
            try encoder.encodeNil()
        },
    )
}

private extension Python::Session {
    nonisolated func expectRejection<Value: Python::Decodable & Sendable>(
        _ key: String,
        as type: Value.Type,
        _ exception: Python::ExceptionName,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws {
        try await expectPythonFailure(.exception(exception), sourceLocation: sourceLocation) {
            _ = try await get(key, as: type)
        }
    }
}
