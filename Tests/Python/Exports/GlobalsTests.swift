//
//  Created by Anton Spivak
//

import Python
import Synchronization
import Testing

// MARK: - GlobalRecord

@PythonExportedClass("Record", module: GlobalsModule.self)
private final class GlobalRecord {
    @PythonProperty
    let value: Int

    init(_ value: Int) {
        self.value = value
    }
}

// MARK: - GlobalScope

private final class GlobalScope: Sendable {
    let seed: Int
    private let count: Mutex<Int> = .init(0)

    var initializationCount: Int {
        count.withLock { $0 }
    }

    init(_ seed: Int) {
        self.seed = seed
    }

    func recordInitialization() {
        count.withLock { $0 += 1 }
    }
}

// MARK: - GlobalsModule

@PythonExportedModule("global_fixture", source: """
assert current is alias
assert current.value == seed
from_source = current.value
""")
private struct GlobalsModule {
    @PythonProperty
    static let version: String = "1.0"

    @PythonProperty(documentation: "The current record.")
    let current: GlobalRecord

    @PythonProperty
    let optional: GlobalRecord?

    private let secret = 42

    init(in context: borrowing Python::Context) throws {
        guard let scope = context.scope as? GlobalScope else {
            throw Python::Failure(.valueError, message: "Missing startup scope")
        }

        scope.recordInitialization()
        current = GlobalRecord(scope.seed)
        optional = nil
    }
}

extension GlobalsModule {
    @PythonProperty("alias")
    var reference: GlobalRecord {
        current
    }

    @PythonProperty
    var seed: Int {
        current.value
    }
}

// MARK: - Constants

@PythonExportedModule("constant_fixture")
private struct Constants {
    @PythonProperty
    static let answer = 42
}

extension Constants {
    @PythonProperty
    var doubled: Int {
        Self.answer * 2
    }
}

// MARK: - PathsModule

@PythonExportedModule("paths_fixture")
private struct PathsModule {
    private let context: Python::Context

    init(in context: Python::Context) {
        self.context = context
    }

    @PythonProperty
    var root: Python::Path {
        get throws {
            try Python::Path("/project", in: context)
        }
    }
}

// MARK: - DuplicateGlobalsModule

@PythonExportedModule("duplicate_globals")
private enum DuplicateGlobalsModule {
    @PythonFunction
    static func answer() -> Int {
        42
    }

    @PythonProperty("answer")
    static let other: Int = 42
}

// MARK: - GlobalsTests

struct GlobalsTests {
    @Test
    func isolatedPerInterpreterGeneration() async throws {
        let runtime = try await Python::Runtime()
        let first = try await makeSession(in: runtime)
        defer { await first.close() }
        let second = try await makeSession(in: runtime)
        defer { await second.close() }

        let initial = GlobalScope(17)
        let replacement = GlobalScope(42)
        try await first.initialize(scope: initial)
        try await second.initialize(scope: replacement)

        // A second initialize keeps the original instance until reset.
        try await first.initialize(scope: replacement)
        try await checkOriginalGlobals(in: first, scope: replacement)
        #expect(initial.initializationCount == 1)
        #expect(replacement.initializationCount == 1)

        try await first.reset()
        try await first.initialize(scope: replacement)
        _ = try await first.evaluate("assert original.value == 42")
        _ = try await second.evaluate("assert fixture.current is original and original.value == 42")
        #expect(replacement.initializationCount == 2)
    }

    private func makeSession(in runtime: Python::Runtime) async throws -> Python::Session {
        try await runtime.session(
            .source("""
            import constant_fixture
            import global_fixture as fixture

            assert fixture.version == "1.0"
            assert constant_fixture.answer == 42
            assert constant_fixture.doubled == 84

            original = fixture.current
            assert original is fixture.alias
            assert fixture.from_source == fixture.seed
            assert fixture.optional is None
            assert not hasattr(fixture, "secret")
            """),
            modules: [GlobalsModule.self, Constants.self],
        )
    }

    private func checkOriginalGlobals(
        in session: Python::Session,
        scope: GlobalScope,
    ) async throws {
        _ = try await session.evaluate("""
        import importlib, inspect, typing
        from global_fixture import current

        assert current is original and original.value == 17
        assert inspect.getattr_static(fixture, "current") is current
        assert importlib.import_module("global_fixture").current is original

        assert typing.get_type_hints(constant_fixture)["answer"] is int
        assert typing.get_type_hints(fixture)["optional"] == fixture.Record | None
        assert "current" in inspect.get_annotations(fixture)
        """, scope: scope)
    }

    @Test
    func globalsWithImportedTypes() async throws {
        try await evaluateInFreshSession(
            """
            import io, inspect, typing, paths_fixture
            from contextlib import redirect_stdout
            from pathlib import Path
            from paths_fixture import root

            assert root == Path("/project")
            assert inspect.get_annotations(paths_fixture)["root"] == "pathlib.Path"
            assert typing.get_type_hints(paths_fixture)["root"] is Path

            with redirect_stdout(io.StringIO()) as output:
                help(paths_fixture)
            text = output.getvalue()
            assert "root" in text and "context" not in text and "__swift_" not in text, text
            """,
            modules: [PathsModule.self],
        )
    }

    @Test
    func startupCanRetryAfterFailedInitialization() async throws {
        let session = try await Python::Runtime().session(modules: [GlobalsModule.self])
        defer { await session.close() }

        let error = try await #require(throws: Python::Failure.self) {
            try await session.initialize()
        }
        #expect(error.message.contains("Missing startup scope"))

        try await session.initialize(scope: GlobalScope(42))
        _ = try await session.evaluate("import global_fixture as f; assert f.current.value == 42")
    }

    @Test
    func stubsDoNotNeedStartupScope() async throws {
        try await withGeneratedStubs(for: [GlobalsModule.self]) { directory in
            let text = try await readText(at: directory.appending("global_fixture.pyi"))
            #expect(text.contains("current: Record"))
            #expect(text.contains("The current record."))
            #expect(text.contains("optional: Record | None"))
            #expect(text.contains("alias: Record"))

            #expect(text.contains("from_source: int"))
            #expect(!text.contains("secret"))
        }
    }

    @Test
    func conflictingNamesAreRejected() async throws {
        let runtime = try await Python::Runtime()
        await #expect(throws: Python::Failure.self) {
            try await runtime.session(modules: [DuplicateGlobalsModule.self])
        }
        try await expectStubFailure(for: DuplicateGlobalsModule.self)
    }
}
