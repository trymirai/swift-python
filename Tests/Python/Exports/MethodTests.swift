//
//  Created by Anton Spivak
//

import Python
import Synchronization
import Testing

// MARK: - MethodModule

@PythonExportedModule("method_fixture")
private enum MethodModule {
    @PythonFunction
    static func scaled(_ value: Int = 1, scale: Int, offset: Int = 0) -> Int {
        value * scale + offset
    }

    @PythonFunction
    static func mixed(_ first: Int = 0, offset adjustment: Int = 0, _ second: Int) -> Int {
        first + second + adjustment
    }
}

// MARK: - Resource

@PythonExportedClass("Resource", module: MethodModule.self)
private final class Resource: Sendable {
    @PythonProperty
    let value: Int

    private let exits: Mutex<[Bool]> = .init([])

    @PythonInit
    init(value: Int, in context: Python::Context) {
        self.value = value + (context.scope as? Int ?? 0)
    }

    @PythonFunction(documentation: "Build a resource.")
    static func make(_ context: Python::Context, _ value: Int, offset: Int = 0) -> Resource {
        Resource(value: value + offset, in: context)
    }

    @PythonFunction("__aenter__", documentation: "Enter the resource.")
    func enter(_ context: Python::Context) async -> Resource {
        self
    }

    @PythonFunction("__aexit__", documentation: "Leave the resource.")
    func exit(
        _ type: Python::Reference?,
        _ value: Python::Reference?,
        _ traceback: Python::Reference?,
    ) async {
        exits.withLock { $0.append(type != nil && value != nil && traceback != nil) }
    }

    @PythonFunction
    func history() -> [Bool] {
        exits.withLock { $0 }
    }
}

extension Resource {
    @PythonFunction
    static func answer() async -> Int {
        42
    }

    @PythonFunction
    func read(scale: Int = 1) -> Int {
        value * scale
    }
}

extension Resource {
    @PythonFunction("__len__")
    func length() -> Int {
        value
    }

    @PythonFunction("__getitem__")
    func item(_ index: Int) throws -> Int {
        guard index >= 0, index < value else {
            throw Python::Failure(.indexError, message: "Invalid index")
        }
        return index + 1
    }

    @PythonFunction("__call__", documentation: "Scale the sum.")
    func call(_ amount: Int, scale: Int = 1) -> Int {
        (value + amount) * scale
    }

    @PythonFunction("__repr__")
    func describe() -> String {
        "Resource(value=\(value))"
    }
}

// MARK: - InvalidExit

@PythonExportedClass("InvalidExit", module: MethodModule.self)
private final class InvalidExit: Sendable {
    @PythonInit
    init() {}

    @PythonFunction("__aenter__")
    static func enter() async -> Int {
        42
    }

    @PythonFunction("__aexit__")
    func exit() async {}
}

// MARK: - InvalidConstructor

@PythonExportedModule("invalid_constructor")
private enum InvalidConstructor {
    @PythonExportedClass
    final class Invalid {
        @PythonFunction("__new__")
        static func create() {}
    }
}

// MARK: - InvalidLookup

@PythonExportedModule("invalid_lookup")
private enum InvalidLookup {
    @PythonExportedClass
    final class Invalid {
        @PythonFunction("__getattribute__")
        func lookup(_ name: String) {}
    }
}

// MARK: - InvalidReserved

@PythonExportedModule("invalid_reserved")
private enum InvalidReserved {
    @PythonExportedClass
    final class Invalid {
        @PythonFunction("__del__")
        func dispose() {}
    }
}

// MARK: - MethodTests

struct MethodTests {
    @Test
    func nativeMethodsAndSignatures() async throws {
        let session = try await Python::Runtime().session(modules: [MethodModule.self])
        defer { await session.close() }

        _ = try await session.evaluate("""
        import inspect, typing
        from inspect import Parameter, signature
        from method_fixture import Resource

        resource = Resource.make(39, offset=2)
        assert resource.value == 42 and Resource(value=1).value == 2
        assert resource.make(2).value == 3 and resource.read(scale=2) == 84
        assert await Resource.answer() == await resource.answer() == 42

        assert isinstance(inspect.getattr_static(Resource, "make"), staticmethod)
        assert resource.make is Resource.make
        assert Resource.make.__qualname__ == "Resource.make"
        assert typing.get_type_hints(Resource.make)["return"] is Resource

        factory = signature(resource.make).parameters
        assert list(factory) == ["value", "offset"]
        assert factory["offset"].kind == Parameter.KEYWORD_ONLY
        assert signature(Resource).parameters["value"].kind == Parameter.KEYWORD_ONLY
        assert list(signature(resource.read).parameters) == ["scale"]
        """, scope: 1)
    }

    @Test
    func argumentLabelsAndDefaults() async throws {
        try await evaluateInFreshSession(
            """
            from inspect import getsource, signature
            from method_fixture import Resource, mixed, scaled
            from unittest import TestCase

            assert scaled(scale=2, offset=1) == 3
            assert scaled(value=5, scale=3) == 15
            assert "*, scale" in getsource(scaled)

            assert mixed(3, 4, offset=5) == 12
            assert mixed(second=3) == 3
            assert list(signature(mixed).parameters) == ["first", "second", "offset"]

            resource = Resource.make(39, offset=2)
            rejects = TestCase().assertRaises
            rejects(TypeError, Resource, 1)
            rejects(TypeError, resource.make, 1, 2)
            rejects(TypeError, resource.read, 2)
            rejects(TypeError, scaled, 2, 3)
            rejects(TypeError, scaled)
            rejects(TypeError, mixed, 1, 2, 3)
            """,
            modules: [MethodModule.self],
        )
    }

    @Test
    func specialMethods() async throws {
        try await evaluateInFreshSession(
            """
            from inspect import Parameter, signature
            from method_fixture import Resource

            resource = Resource(value=3)
            assert repr(resource) == "Resource(value=3)"
            assert len(resource) == 3 and resource[1] == 2 and list(resource) == [1, 2, 3]
            assert resource(4, scale=2) == 14

            constructor = signature(Resource)
            assert constructor == Resource.__signature__
            assert list(constructor.parameters) == ["value"]

            call = signature(resource)
            assert call == signature(resource.__call__)
            assert list(call.parameters) == ["amount", "scale"]
            assert call.parameters["scale"].kind == Parameter.KEYWORD_ONLY
            """,
            modules: [MethodModule.self],
        )
    }

    @Test
    func pythonChecksProtocolsAtUse() async throws {
        try await evaluateInFreshSession(
            """
            from method_fixture import InvalidExit, Resource
            from unittest import TestCase

            case = TestCase()
            entered = False
            with case.assertRaises(TypeError):
                async with InvalidExit() as value:
                    entered = value == 42
            assert entered

            with case.assertRaises(ValueError):
                len(Resource(value=-1))
            """,
            modules: [MethodModule.self],
        )
    }

    @Test
    func asyncContextManagement() async throws {
        try await evaluateInFreshSession(
            """
            import inspect, typing
            from method_fixture import Resource
            from unittest import TestCase

            resource = Resource.make(42)
            assert inspect.iscoroutinefunction(Resource.__aenter__)
            assert inspect.iscoroutinefunction(resource.__aexit__)
            assert list(inspect.signature(Resource.__aenter__).parameters) == ["self"]
            assert not inspect.signature(resource.__aenter__).parameters
            exit_parameters = inspect.signature(resource.__aexit__).parameters
            assert list(exit_parameters) == ["type", "value", "traceback"]
            assert typing.get_type_hints(Resource.__aenter__)["return"] is Resource
            assert "async def __aexit__(" in inspect.getsource(Resource.__aexit__)

            async with resource as opened:
                assert opened is resource
            assert resource.history() == [False]

            failure = ValueError("expected")
            with TestCase().assertRaises(ValueError) as caught:
                async with resource:
                    raise failure
            assert caught.exception is failure
            assert resource.history() == [False, True]
            """,
            modules: [MethodModule.self],
        )
    }

    @Test
    func helpShowsPythonMethodsAndHidesBridgeDetails() async throws {
        try await evaluateInFreshSession(
            """
            from contextlib import redirect_stdout
            from io import StringIO
            from method_fixture import Resource

            with redirect_stdout(StringIO()) as output:
                help(Resource)
            text = output.getvalue()

            for term in (
                "__aenter__", "__aexit__", "Enter the resource.", "Leave the resource.",
                "__call__", "Scale the sum.", "__getitem__", "__len__", "__repr__",
                "Static methods", "Build a resource.", "*, offset",
            ):
                assert term in text, (term, text)

            for term in (
                "_swift_python_runtime", "_swift_fields", "_swift_peer",
                "_ConstructorSignature", "__swift_",
            ):
                assert term not in text, (term, text)
            """,
            modules: [MethodModule.self],
        )
    }

    @Test
    func stubSignatures() async throws {
        try await withGeneratedStubs(for: [MethodModule.self]) { directory in
            let text = try await readText(at: directory.appending("method_fixture.pyi"))
            let make = "def make(value: int, *, offset: int = ...) -> Resource"
            #expect(text.contains("@staticmethod\n    \(make)"))
            #expect(text.contains("@staticmethod\n    async def answer() -> int"))
            #expect(text.contains("def __init__(self, *, value: int) -> None"))
            #expect(!text.contains("context:"))

            #expect(text.contains("async def __aenter__(self) -> Resource"))
            #expect(text.contains("async def __aexit__("))
            #expect(text.contains("@staticmethod\n    async def __aenter__() -> int"))

            #expect(text.contains("def __len__(self) -> int"))
            #expect(text.contains("def __getitem__(self, index: int) -> int"))
            #expect(text.contains("def __call__(self, amount: int, *, scale: int = ...) -> int"))
            #expect(text.contains("def __repr__(self) -> str"))

            #expect(text.contains("def read(self, *, scale: int = ...) -> int"))
            #expect(text.contains("def scaled(value: int = ..., *, scale: int, offset: int = ...)"))
            #expect(text.contains("def mixed(first: int, second: int, /, *, offset: int = ...)"))
        }
    }

    private static let reservedMethods: [(any Python::ModuleHost.Type, String)] = [
        (InvalidConstructor.self, "__new__"),
        (InvalidLookup.self, "__getattribute__"),
        (InvalidReserved.self, "__del__"),
    ]

    @Test(arguments: reservedMethods)
    func rejectReservedMethods(_ module: any Python::ModuleHost.Type, name: String) async throws {
        let session = try await Python::Runtime().session(modules: [module])
        defer { await session.close() }

        let error = try await #require(throws: Python::Failure.self) {
            try await session.initialize()
        }
        #expect(error.message.contains(name))
        try await expectStubFailure(for: module, containing: name)
    }
}
