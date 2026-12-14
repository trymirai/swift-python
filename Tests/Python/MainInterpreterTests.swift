//
//  Created by Anton Spivak
//

#if os(macOS) || os(Linux)

import Python
import Testing

@PythonExportedModule("main_bridge")
private enum MainBridge {
    @PythonFunction
    static func double(_ number: Int) async throws -> Int {
        number * 2
    }
}

// Each test needs a fresh process because a main session can only be created once.
@Suite(.timeLimit(.minutes(1)))
struct MainInterpreterTests {
    @Test
    func mainAndDefaultSessionsCoexist() async {
        await #expect(processExitsWith: .success) {
            let runtime = try await Python::Runtime()
            let main = try await runtime.session(interpreter: .main, modules: [MainBridge.self])
            defer { await main.close() }
            let function = try await defineMainFunction(in: main)
            try await expectPythonFailure(.runtime) {
                _ = try await runtime.session(.source("double = None"), interpreter: .main)
            }

            let other = try await runtime.session()
            defer { await other.close() }
            try await checkIsolation(of: other, from: function)

            try await other.reset()
            try await expectPythonFailure(.runtime) { try await main.reset() }
            let answer: Int = try await main.call(function, arguments: [21])
            try #require(answer == 42)

            await main.close()
            try await expectPythonFailure(.closed) {
                _ = try await main.call(function, arguments: [21], as: Int.self)
            }
            try await expectMainUnavailable()
            _ = try await other.evaluate("assert 6 * 7 == 42")
        }
    }

    @Test
    func onlyOneRuntimeCanClaimMainEvenBeforeStartup() async {
        await #expect(processExitsWith: .success) {
            let sessions = try await claimMainConcurrently()
            try #require(sessions.count == 1)
            await sessions[0].close()
            try await expectMainUnavailable()
        }
    }

    @Test
    func failedPreparationLeavesMainAvailableForAProject() async {
        await #expect(processExitsWith: .success) {
            try await ProjectFixture.withFixture { fixture in
                let runtime = fixture.runtime
                _ = try await #require(throws: (any Error).self) {
                    try await runtime.session(
                        interpreter: .main,
                        packages: [.directory(fixture.root.appending("missing").string)],
                    )
                }

                let project = try await fixture.prepareResources()
                let session = try await runtime.session(project, interpreter: .main)
                defer { await session.close() }

                _ = try await session.evaluate("""
                import _interpreters
                assert _interpreters.get_current() == _interpreters.get_main()
                assert answer() == 41
                """)
            }
        }
    }

    @Test
    func closingMainDrainsPendingPythonTasks() async {
        await #expect(processExitsWith: .success) {
            try await withTemporaryDirectory { directory in
                let marker = directory.appending("cancelled")
                let session = try await Python::Runtime().session(interpreter: .main)
                try await session.set(marker.string, forKey: "marker")
                _ = try await session.evaluate("""
                import asyncio
                from pathlib import Path

                async def background():
                    try:
                        await asyncio.Event().wait()
                    finally:
                        Path(marker).write_text("done")

                task = asyncio.create_task(background())
                await asyncio.sleep(0)
                assert not task.done()
                """)

                await session.close()
                try #require(try await readText(at: marker) == "done")
            }
        }
    }

    @Test
    func failedMainStartupCannotRunAgainWithPartialState() async {
        await #expect(processExitsWith: .success) {
            let runtime = try await Python::Runtime()
            let session = try await runtime.session(
                .source("""
                if 'marker' not in globals():
                    marker = True
                    raise ValueError('startup')
                """),
                interpreter: .main,
            )
            defer { await session.close() }

            try await expectPythonFailure(.exception(.valueError)) {
                try await session.initialize()
            }
            try await expectPythonFailure(.closed) { try await session.initialize() }
            try await expectPythonFailure(.runtime) {
                _ = try await runtime.session(interpreter: .main)
            }
        }
    }
}

private func defineMainFunction(in session: Python::Session) async throws -> Python::Reference {
    try #require(session.interpreter == .main)
    _ = try await session.evaluate("""
    import _interpreters, main_bridge
    assert _interpreters.get_current() == _interpreters.get_main()

    async def double(x):
        return await main_bridge.double(x)
    """)
    return try await session.get("double")
}

private func checkIsolation(
    of session: Python::Session,
    from function: Python::Reference,
) async throws {
    try #require(session.interpreter == .subinterpreter)
    _ = try await session.evaluate("""
    import _interpreters
    current, *_ = _interpreters.get_current()
    assert current != _interpreters.get_main()[0]
    assert _interpreters.get_config(current).gil == "own"
    assert "double" not in globals()
    """)

    _ = try await #require(throws: Python::Failure.self) {
        try await session.call(function, arguments: [1], as: Int.self)
    }
}

private func claimMainConcurrently() async throws -> [Python::Session] {
    try await withThrowingTaskGroup(of: Python::Session?.self) { group in
        for _ in 0 ..< 8 {
            group.addTask { try await claimMain() }
        }
        return try await group.compactMap { $0 }.reduce(into: []) { $0.append($1) }
    }
}

private func claimMain() async throws -> Python::Session? {
    let runtime = try await Python::Runtime()
    do {
        return try await runtime.session(interpreter: .main)
    } catch let error as Python::Failure where error.kind == .runtime {
        return nil
    }
}

private func expectMainUnavailable(
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    try await expectPythonFailure(.runtime, sourceLocation: sourceLocation) {
        _ = try await Python::Runtime().session(interpreter: .main)
    }
}

#endif
