//
//  Created by Anton Spivak
//

@testable import Python
import Testing

// MARK: - PlanningTests

struct PlanningTests {
    @Test
    func `only reachable class members participate in validation`() async throws {
        let runtime = try await Python::Runtime()
        try await withSession(runtime.session(modules: [AnnotationHost.self])) { session in
            _ = try await session.evaluate("import annotation_host")
        }
        let invalid: [any Python::ModuleHost.Type] = [InvalidClassHost.self, DerivedHost.self]
        for module in invalid {
            let failure = try await #require(throws: Python::Failure.self) {
                try await runtime.session(modules: [module])
            }
            #expect(failure.message.contains("first unlabeled parameter"))
            try await expectStubFailure(for: module, containing: "first unlabeled parameter")
        }
    }

    @Test
    func `runtime and stub planning encode identical declarations and callback IDs`() async throws {
        // The child selects its base module, which has functions, an initializer,
        // properties and source that would raise if installed.
        let definitions = try Python::ModuleDefinition.Catalog.resolve([
            StubChildModule.self,
            AnnotationHost.self,
        ])
        let installed = try Python::ExportPlan(definitions)
        let stubs = try Python::ExportPlan.schema(for: definitions)
        #expect(!installed.dispatch.isEmpty)
        try await withSession(Python::Runtime().session()) { session in
            try await session.set(installed.schema, forKey: "installed")
            try await session.set(stubs, forKey: "stubs")
            _ = try await session.evaluate("assert installed == stubs")
        }
    }

    @Test
    func `aliases preserve literal values in live annotations and stubs`() async throws {
        let runtime = try await Python::Runtime()
        try await withSession(runtime.session(modules: [AnnotationHost.self])) { session in
            _ = try await session.evaluate("""
            import annotation_host, typing
            echo = annotation_host.typing
            assert echo('typing.Literal') == 'typing.Literal'
            hints = typing.get_type_hints(echo)
            assert hints['value'] == hints['return'] == typing.Literal['typing.Literal', 'usual']
            """)
        }
        try await withGeneratedStubs(for: [AnnotationHost.self]) { destination in
            let stub = try await readText(at: destination.appending("annotation_host.pyi"))
            #expect(stub.contains("_typing.Literal['typing.Literal', 'usual']"))
        }
    }
}

// MARK: - AnnotationHost

@PythonExportedModule("annotation_host")
private enum AnnotationHost {
    enum Choice: String, CaseIterable {
        case literal = "typing.Literal"
        case usual
    }

    @PythonFunction("typing")
    static func echo(_ value: Choice) -> Choice {
        value
    }
}

// MARK: - InvalidClassHost

@PythonExportedModule("invalid_class_host")
private enum InvalidClassHost {}

// MARK: - InvalidContextPlacement

@PythonExportedClass("Invalid", module: InvalidClassHost.self)
private class InvalidContextPlacement {
    @PythonFunction
    func injected(_ value: Int, _ context: Python::Context) {}
}

// MARK: - DerivedHost

@PythonExportedModule("derived_host")
private enum DerivedHost {}

// MARK: - DerivedContextPlacement

@PythonExportedClass("Derived", module: DerivedHost.self)
private final class DerivedContextPlacement: InvalidContextPlacement {}
