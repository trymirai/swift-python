//
//  Created by Anton Spivak
//

import Python
import Testing

// MARK: - Choice

private enum Choice: String, Sendable, CaseIterable {
    case automatic = "auto"
    case selected
}

// MARK: - Item

@PythonUnion
private enum Item: Sendable {
    case number(Int)
    case text(value: String)
    case entry(Entry)
}

// MARK: - Chunk

private struct Chunk: Python::Bytes {
    let data: [UInt8] = []
    func withBytes<Result: ~Copyable>(_ body: (Span<UInt8>) throws -> Result) rethrows -> Result {
        try body(data.span)
    }
}

// MARK: - OutputOnly

@PythonUnion
private enum OutputOnly: Python::Encodable {
    case chunk(Chunk)
    case value(Int)
}

// MARK: - InputOnly

@PythonUnion
private enum InputOnly: Python::Decodable {
    case text(String)
    case value(Int)
}

// MARK: - Entry

@PythonExportedClass("Entry", module: Contract.self)
private final class Entry: Sendable {
    @PythonProperty
    let name: String

    @PythonInit
    init(_ source: String) {
        name = source
    }

    @PythonInit
    init(_ source: borrowing Span<UInt8>, name: String) {
        self.name = "\(name):\(source.count)"
    }

    @PythonFunction
    func read(_ input: Int) -> Int {
        input
    }

    @PythonFunction
    func read(_ input: String) -> String {
        input
    }
}

// MARK: - Contract

@PythonExportedModule("contract_fixture")
private enum Contract {
    @PythonProperty
    static let defaultChoice: Choice = .automatic

    @PythonProperty
    static let selected: Choice? = .selected

    @PythonFunction
    static func identity(_ item: Item) -> Item {
        item
    }

    @PythonFunction
    static func convert(_ input: InputOnly) -> OutputOnly {
        switch input {
        case .text:
            .chunk(Chunk())
        case let .value(value):
            .value(value)
        }
    }

    @PythonFunction
    static func choose(_ value: Choice = .automatic) -> Choice {
        value
    }

    @PythonFunction
    static func option(_ value: Choice? = nil) async -> Choice? {
        value
    }

    @PythonFunction
    static func value(_ input: Int) async -> Int {
        input
    }

    @PythonFunction
    static func value(_ input: String) async -> String {
        input
    }

    @PythonFunction
    static func opaque(_ input: Unreachable, rank: Int = Self.unreachable()) -> Int {
        rank
    }

    @PythonFunction
    static func opaque(_ input: String, rank: Int = Self.unreachable()) -> String {
        input
    }

    struct Unreachable: Python::Decodable {
        init(
            from decoder: borrowing Python::Decoder,
            in context: borrowing Python::Context,
        ) throws {
            Issue.record("A user decoder ran while selecting an overload")
        }
    }

    static func unreachable() -> Int {
        Issue.record("A default ran while selecting an overload")
        return -1
    }

    @PythonFunction
    static func size(_ input: borrowing UTF8Span, times: Int = 1) -> Int {
        input.span.count * times
    }

    @PythonFunction
    static func size(_ input: borrowing Span<UInt8>, times: Int) -> Int {
        input.count * times
    }

    @PythonFunction
    static func inspect(
        _ callable: Python::Callable,
        _ module: Python::Module,
        _ iterator: Python::Iterator,
        _ stream: Python::AsyncIterator,
    ) -> Python::Callable {
        callable
    }

    @PythonFunction
    static func parse<T>(_ value: String, _ output: Python::TypeForm<T>) throws -> T {
        try output { constructor in
            try constructor(value).decode(as: T.self)
        }
    }

    typealias Result = String

    @PythonFunction
    static func target<Result>(
        _ value: Contract.Result,
        _ output: Python::TypeForm<Result>,
    ) async throws -> Result {
        await Task.yield()
        let converted = try output { constructor, python in
            let argument = try python.encode(value)
            return try constructor(argument).decode(as: Python::Reference.self)
        }
        await Task.yield()
        return try output.decode(converted)
    }

    @PythonFunction
    static func integer(_ value: String) async throws -> Int {
        try await target(value, .init(Int.self))
    }
}

// MARK: - Aliases

@PythonExportedModule("aliases", source: """
import typing
type UserID = int
type OrderID = int
type Orders = list[OrderID]
type Input = int | str
type Mode = typing.Literal["auto", "selected"]
""")
private enum Aliases {
    enum Other: String, CaseIterable {
        case disabled
    }

    @PythonUnion
    enum Setting: Python::Encodable, Python::Decodable {
        case mode(Mode)
        case other(Other)
    }

    @PythonUnion
    enum Payload {
        case number(Aliases.UserID)
        case text(String)
    }

    @PythonProperty
    static let current: UserID = 7

    @PythonFunction
    static func lookup(
        _ user: UserID,
        _ order: Aliases.OrderID,
        _ raw: Int,
    ) -> [String: [OrderID]?] {
        ["orders": [user, order, raw]]
    }

    @PythonFunction
    static func echo(_ input: Aliases.Input) -> Input {
        input
    }

    @PythonFunction
    static func echo(_ input: Double) -> Double {
        input
    }

    @PythonFunction
    // swiftformat:disable:next typeSugar
    static func items(_ ids: Optional<Array<UserID>>) -> [UserID]? {
        ids
    }

    @PythonFunction
    static func orders(_ values: [Aliases.Orders]) -> Orders? {
        values.first
    }

    @PythonFunction
    static func payload(_ value: Payload) -> Payload {
        value
    }

    @PythonFunction
    static func setting(_ value: Setting) -> Setting {
        value
    }
}

@PythonExportedModule
private extension Aliases {
    typealias UserID = Int
    typealias OrderID = Int
    typealias Orders = [OrderID]
    typealias Input = Payload
    typealias Mode = Choice
}

// MARK: - DuplicateName

@PythonExportedModule("duplicate_alias", source: "type ID = int")
private enum DuplicateName {
    @PythonFunction("ID")
    static func identifier() -> Int {
        1
    }
}

@PythonExportedModule
private extension DuplicateName {
    typealias ID = Int
}

// MARK: - Overlap

@PythonExportedModule("overlapping_cases")
private enum Overlap {
    @PythonUnion
    enum Input {
        case text(String)
        case choice(Choice)
    }

    @PythonFunction
    static func read(_ input: Alias) {}
}

@PythonExportedModule
private extension Overlap {
    typealias Alias = Input
}

// MARK: - ContractTests

struct ContractTests {
    @Test
    func invalidBindingsFailDuringPlanning() async throws {
        try await expectStubFailure(for: Overlap.self, containing: "PythonUnion")
        try await expectStubFailure(for: DuplicateName.self, containing: "declared twice")
        let runtime = try await Python::Runtime()
        await #expect(throws: Python::Failure.self) {
            try await runtime.session(modules: [DuplicateName.self])
        }
        let session = try await runtime.session(modules: [Overlap.self])
        defer { await session.close() }
        await #expect(throws: Python::Failure.self) {
            try await session.initialize()
        }
    }

    @Test
    func inferredContracts() async throws {
        let session = try await Python::Runtime().session(modules: [Contract.self])
        defer { await session.close() }

        _ = try await session.evaluate(#"""
        import inspect, typing, sys
        import contract_fixture as c
        assert c.defaultChoice == "auto" and c.selected == "selected"
        assert c.choose() == "auto" and c.choose("selected") == "selected"
        assert await c.option("auto") == "auto" and await c.option() is None
        assert await c.option(None) is None
        assert typing.get_type_hints(c.choose)["value"] == typing.Literal["auto", "selected"]
        assert c.convert("text") == b"" and c.convert(42) == 42
        entry = c.Entry("abc")
        assert c.identity(5) == 5 and c.identity("test") == "test"
        assert c.identity(entry) is entry
        class Impostor:
            @property
            def __class__(self):
                raise AssertionError("executed a hook while selecting a case")
        try:
            c.identity(Impostor())
        except TypeError:
            pass
        else:
            raise AssertionError("accepted a fake native type")
        assert c.Entry(b"abc", name="x").name == "x:3"
        assert c.Entry(memoryview(b"xyz"), name="y").name == "y:3"
        assert c.size("Пр") == 4 and c.size(b"ab", times=3) == 6
        assert "times" in inspect.signature(c.size).parameters
        assert inspect.signature(c.Entry)
        assert len(c.Entry.__overloads__) == 2
        assert entry.read(3) == 3 and entry.read("abc") == "abc"
        assert inspect.iscoroutinefunction(c.value)
        assert await c.value(3) == 3 and await c.value(input="abc") == "abc"
        assert "input" in inspect.signature(c.value).parameters
        assert typing.get_type_hints(c.value) == {"input": int | str, "return": int | str}
        assert typing.get_type_hints(entry.read) == {"input": int | str, "return": int | str}
        assert "input" in inspect.signature(entry.read).parameters
        async def updates():
            yield "ok"
        assert c.inspect(len, sys, iter(()), updates()) is len
        for check in (lambda: c.opaque("ambiguous"), lambda: c.identity(False),
                      lambda: c.Entry(b"abc"), lambda: c.Entry("abc", name="no"), lambda: c.size(b"abc"),
                      lambda: c.inspect(None, sys, iter(()), updates()),
                      lambda: c.inspect(len, None, iter(()), updates()),
                      lambda: c.inspect(len, sys, [], updates()),
                      lambda: c.inspect(len, sys, iter(()), [])):
            try:
                check()
            except TypeError:
                pass
            else:
                raise AssertionError(check)
        try:
            c.choose("missing")
        except ValueError:
            pass
        else:
            raise AssertionError("invalid case")
        """#)
    }

    @Test
    func typeForms() async throws {
        let session = try await Python::Runtime().session(modules: [Contract.self])
        defer { await session.close() }

        _ = try await session.evaluate(#"""
        import asyncio, inspect, typing
        import contract_fixture as c
        from dataclasses import dataclass
        @dataclass
        class Label:
            value: str
        for function in (c.parse, c.target):
            hints = typing.get_type_hints(function)
            assert typing.get_origin(hints["output"]) is typing.TypeForm
            assert typing.get_args(hints["output"]) == function.__type_params__ == (hints["return"],)
            assert "TypeForm[T]" in str(inspect.signature(function))
        assert c.parse("17", int) == 17
        assert c.parse("abc", output=list[str]) == ["a", "b", "c"]
        assert await c.integer("42") == 42
        values = await asyncio.gather(c.target("17", int), c.target("hi", output=Label))
        assert values == [17, Label("hi")]
        try:
            await c.target("x", 42)
        except TypeError:
            pass
        else:
            raise AssertionError("accepted an invalid constructor")
        """#)
    }

    @Test
    func nativeTypeFormsAreBoundToOneGeneration() async throws {
        let runtime = try await Python::Runtime()
        let session = try await runtime.session()
        defer { await session.close() }
        let form = try await session.enqueue { _ in
            try Python::TypeForm(Int.self)
        }
        try await session.enqueue { _ throws in
            #expect(try Contract.parse("42", form) == 42)
            #expect(try form.decode(42) == 42)
            #expect(try Contract.parse("text", .init(String.self)) == "text")
            #expect(try Contract.parse("1.5", .init(Double.self)) == 1.5)
            #expect(try Contract.parse("", .init(Bool.self)) == false)
            #expect(throws: Python::Failure.self) { try Python::TypeForm([Int].self) }
        }
        let other = try await runtime.session()
        defer { await other.close() }
        await #expect(throws: Python::Failure.self) {
            try await other.enqueue { _ in try form.decode(42) }
        }
        try await session.reset()
        await #expect(throws: Python::Failure.self) {
            try await session.enqueue { _ in try form.decode(42) }
        }
        await #expect(throws: Python::Failure.self) {
            try await session.enqueue { _ in try Contract.parse("42", form) }
        }
    }

    @Test
    func aliasesPreserveUseSiteNamesAndMatching() async throws {
        let session = try await Python::Runtime().session(modules: [Aliases.self])
        defer { await session.close() }
        _ = try await session.evaluate(#"""
        import aliases as a
        import inspect, typing
        hints = typing.get_type_hints(a.lookup)
        assert hints["user"] is a.UserID and hints["order"] is a.OrderID
        assert hints["raw"] is int and hints["return"] == dict[str, list[a.OrderID] | None]
        assert a.lookup(a.current, 8, 9) == {"orders": [7, 8, 9]}
        assert typing.get_type_hints(a.items)["ids"] == list[a.UserID] | None
        assert typing.get_type_hints(a.orders) == {"values": list[a.Orders], "return": a.Orders | None}
        assert a.orders([[1, 2]]) == [1, 2]
        assert typing.get_type_hints(a.payload)["value"] == a.UserID | str
        assert typing.get_type_hints(a.setting)["value"] == a.Mode | typing.Literal["disabled"]
        assert a.setting("auto") == "auto" and a.setting("disabled") == "disabled"
        assert a.echo("a") == "a" and a.echo(4) == 4 and a.echo(1.5) == 1.5
        assert "aliases.Input" in str(inspect.signature(a.echo))
        """#)

        try await withGeneratedStubs(for: [Aliases.self]) { destination in
            let source = try await readText(at: destination.appending("aliases.pyi"))
            #expect(source.contains("current: UserID"))
            #expect(source
                .contains(
                    "lookup(user: UserID, order: OrderID, raw: int) -> dict[str, list[OrderID] | None]",
                ))
            #expect(source.contains("items(ids: list[UserID] | None) -> list[UserID] | None"))
            #expect(source.contains("echo(input: Input) -> Input"))
            #expect(source.contains("orders(values: list[Orders]) -> Orders | None"))
            #expect(source.contains("payload(value: UserID | str) -> UserID | str"))
            #expect(source.contains("setting(value: Mode | typing.Literal['disabled'])"))
        }
    }

    @Test
    func inferredStubs() async throws {
        try await withGeneratedStubs(for: [Contract.self]) { destination in
            let source = try await readText(at: destination.appending("contract_fixture.pyi"))
            #expect(source.contains("def identity(item: int | str | Entry) -> int | str | Entry"))
            #expect(source.contains("Literal['auto', 'selected']"))
            #expect(source
                .contains("async def target[T](value: str, output: _typing.TypeForm[T]) -> T"))
            #expect(source.contains("def parse[T](value: str, output: _typing.TypeForm[T]) -> T"))
            #expect(source.contains("def __init__(self, source: str)"))
            #expect(source.contains("bytes | bytearray | memoryview | array.array"))
            #expect(source.contains("typing.Callable"))
            #expect(source.contains("types.ModuleType"))
            #expect(source.contains("typing.Iterator"))
            #expect(source.contains("typing.AsyncIterator"))
        }
    }
}
