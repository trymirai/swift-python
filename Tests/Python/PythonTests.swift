//
//  Created by Anton Spivak
//

import _NIOFileSystem
internal import libpythontestsupport
@testable import Python
import SystemPackage
import Testing

@Test
func embeddedStandardLibrarySupportsSourceResourcesAndOverrides() async throws {
    #if RemoteDebugging && (os(macOS) || os(Linux))
    let remoteDebugging = "True"
    #else
    let remoteDebugging = "False"
    #endif

    let code = #"""
    import _swift_python, inspect, json, sys, sysconfig
    from importlib.resources import files
    from importlib.util import find_spec
    from pathlib import Path

    assert json.__file__ == "embedded:/stdlib/json/__init__.py"
    assert "def dumps(" in inspect.getsource(json.dumps)
    resources = files("json")
    assert "def dumps(" in resources.joinpath("__init__.py").read_text()
    assert "decoder.py" in {entry.name for entry in resources.iterdir()}

    assert find_spec("this").origin == str(Path(override_path))

    assert not _swift_python.is_directory("jso")
    assert _swift_python.children("").count("json") == 1
    for lookup in (_swift_python.read, _swift_python.module, _swift_python.children,
                   _swift_python.is_file, _swift_python.is_directory):
        try:
            lookup("json/__init__.py\x00ignored")
        except ValueError:
            pass
        else:
            raise AssertionError("Embedded names must reject NUL characters")

    assert sysconfig.get_config_var("MULTIARCH") == sys.implementation._multiarch
    assert sys.is_remote_debug_enabled() is \#(remoteDebugging)
    assert sysconfig.get_config_var("Py_REMOTE_DEBUG") == int(\#(remoteDebugging))
    """#
    try await withTemporaryDirectory { directory in
        let override = directory.appending("this.py")
        try await "".write(toFileAt: override)
        let session = try await Python::Runtime().session(directory: directory.string)
        try await withSession(session) { session in
            try await session.set(override.string, forKey: "override_path")
            _ = try await session.evaluate(code)
        }
    }
}

@Test
func bundledNativeModulesAreUsable() async throws {
    let source = """
    import _decimal, bz2, ctypes, lzma, sqlite3, ssl, zlib
    from compression import zstd
    from xml.parsers import expat

    callback = ctypes.CFUNCTYPE(ctypes.c_int, ctypes.c_int)(lambda value: value + 1)
    assert callback(41) == 42
    assert _decimal.Decimal("0.1") + _decimal.Decimal("0.2") == _decimal.Decimal("0.3")
    assert expat.ParserCreate().Parse("<root/>", True)
    assert ssl.create_default_context().verify_mode == ssl.CERT_REQUIRED

    payload = b"swift-python"
    for codec in (bz2, lzma, zlib, zstd):
        assert codec.decompress(codec.compress(payload)) == payload

    with sqlite3.connect(":memory:") as database:
        database.execute("CREATE VIRTUAL TABLE documents USING fts5(text)")
        assert database.serialize()

    """
    try await evaluateInFreshSession(source)
}

@Test
func interactiveSessions() async throws {
    let runtime = try await Python::Runtime()
    let first = try await runtime.session(directory: "/tmp")
    let second = try await runtime.session()

    try await checkConcurrentEvaluations(in: first, and: second)
    try await checkInteractiveErrors(in: first)
    try await expectStdout("40\n", from: "counter", in: first)

    try await first.reset()
    try await expectStdout("False\n", from: "'counter' in globals()", in: first)
    try await expectStdout("7\n", from: "_", in: second)

    await first.close()
    await #expect(throws: Python::Failure.self) {
        try await first.evaluate("1")
    }
    await second.close()
}

private func checkConcurrentEvaluations(
    in first: Python::Session,
    and second: Python::Session,
) async throws {
    async let initial = first.evaluate(
        """
        import sys
        counter = 40
        assert sys.path[0] == "/tmp"

        def fail():
            raise ValueError("from an earlier block")

        print("diagnostic", file=sys.stderr)
        counter + 2
        """,
        filename: "<initial>",
    )
    async let other = second.evaluate("""
    import asyncio
    assert "counter" not in globals()
    await asyncio.sleep(0)
    7
    """)

    let (firstExecution, secondExecution) = try await (initial, other)
    #expect(firstExecution.end == .finished)
    #expect(firstExecution.output.stdout == "42\n")
    #expect(firstExecution.output.stderr == "diagnostic\n")

    #expect(secondExecution.end == .finished)
    #expect(secondExecution.output.stdout == "7\n")
}

private func checkInteractiveErrors(in session: Python::Session) async throws {
    let error = try await session.requireFailure(
        evaluating: "print('before'); fail()",
        filename: "<failure>",
    )
    #expect(error.output?.stdout == "before\n")
    #expect(error.output?.stderr == error.traceback)
    #expect(error.traceback?.contains("<failure>") == true)
    #expect(error.traceback?.contains("<initial>") == true)
    #expect(error.traceback?.contains("raise ValueError") == true)

    for source in ["raise SystemExit(1)", "raise KeyboardInterrupt()"] {
        await #expect(throws: Python::Failure.self) {
            try await session.evaluate(source)
        }
    }
}

#if os(macOS)
@Test
func systemTrust() {
    #expect(CPython_CheckSystemTrust() == 0)
}
#endif

@Test
func sourceInitialization() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session(.source("counter = 40\nprint('initialized')"))

    #expect(await session.startupOutput == nil)
    try await session.initialize()
    #expect(await session.startupOutput?.stdout == "initialized\n")
    try await expectStdout("42\n", from: "counter += 2; counter", in: session)

    try await session.reset()
    try await expectStdout("40\n", from: "counter", in: session)
    await session.close()

    let failed = try await runtime.session(.source("raise ValueError('initialization failed')"))
    defer { await failed.close() }
    let error = try await #require(throws: Python::Failure.self) {
        try await failed.initialize()
    }
    #expect(error.traceback?.contains("ValueError: initialization failed") == true)
    #expect(error.output?.stderr == error.traceback)
}

@Test
func temporaryFixturePathsResolveSymbolicParents() async throws {
    try await withTemporaryDirectory { root in
        let directory = root.appending("directory")
        let alias = root.appending("alias")
        try await FileSystem.shared.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
        )
        try await FileSystem.shared.createSymbolicLink(at: alias, withDestination: directory)

        try await withTemporaryDirectory(prefix: alias) { path in
            #expect(path.starts(with: directory))
        }
    }
}

@Test(.timeLimit(.minutes(1)))
func cancellationInterruptsPythonAfterItReplacesItsTrace() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session()
    try await withSession(session) { session in
        try await session.initialize()
        let execution = try await runUntilInterrupted(
            """
            import sys, time
            sys.settrace(None)
            print("trace replaced")
            deadline = time.monotonic() + 3
            while time.monotonic() < deadline:
                pass
            print("continued past timeout")
            """,
            in: session,
            afterOutput: "trace replaced",
            delay: .seconds(1),
        )
        #expect(execution.end == .stopped)
        #expect(execution.output.stdout == "trace replaced\n")
    }
}

// MARK: - Cancellation

func nextSignal<Signal: Sendable>(from stream: AsyncStream<Signal>) async -> Signal? {
    var iterator = stream.makeAsyncIterator()
    return await iterator.next()
}

// The timer cancels the operation and the group waits for its cleanup and result.
func withHostDeadline<Result: Sendable>(
    _ duration: Duration,
    _ operation: @escaping @Sendable () async throws -> Result,
) async throws -> Result {
    try await withThrowingTaskGroup(of: Result?.self) { group in
        group.addTask { .some(try await operation()) }
        group.addTask {
            try? await Task.sleep(for: duration)
            return nil
        }
        defer { group.cancelAll() }

        for try await result in group {
            if let result {
                return result
            }
            group.cancelAll()
        }
        preconditionFailure("The operation must finish before the group exits.")
    }
}

// Synchronize cancellation with the blocking call so startup time does not affect the test.
func runUntilInterrupted(
    whenReady ready: ExecutionPause.Signal,
    signals: Int = 1,
    delay: Duration? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: @escaping @Sendable () async throws -> Python::Execution,
) async throws -> Python::Execution {
    try await withThrowingTaskGroup(of: Python::Execution.self) { group in
        group.addTask {
            defer { ready.continuation.finish() }
            return try await operation()
        }

        var entries = ready.stream.makeAsyncIterator()
        for _ in 0 ..< signals {
            guard await entries.next() != nil else {
                let result = try await #require(group.next(), sourceLocation: sourceLocation)
                Issue.record(
                    "Execution returned before signalling readiness for interruption.",
                    sourceLocation: sourceLocation,
                )
                return result
            }
        }
        if let delay {
            try await Task.sleep(for: delay)
        }
        group.cancelAll()
        return try await #require(group.next(), sourceLocation: sourceLocation)
    }
}

func runUntilInterrupted(
    _ source: String,
    in session: Python::Session,
    afterOutput marker: String,
    delay: Duration? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws -> Python::Execution {
    let ready = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    return try await runUntilInterrupted(
        whenReady: ready,
        delay: delay,
        sourceLocation: sourceLocation,
    ) {
        try await session.evaluate(source) { stream, text in
            if stream == .stdout, text.contains(marker) {
                ready.continuation.yield(())
            }
        }
    }
}

// MARK: - Session fixtures

func evaluateInFreshSession(
    _ source: String,
    modules: [any Python::ModuleHost.Type] = [],
) async throws {
    let session = try await Python::Runtime().session(modules: modules)
    try await withSession(session) { session in
        _ = try await session.evaluate(source)
    }
}

func withSession(
    _ session: Python::Session,
    _ test: (Python::Session) async throws -> Void,
) async rethrows {
    defer { await session.close() }
    try await test(session)
}

func expectStdout(
    _ expected: String,
    from source: String,
    in session: Python::Session,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    let execution = try await session.evaluate(source)
    #expect(execution.output.stdout == expected, sourceLocation: sourceLocation)
}

// MARK: - File fixtures

func withTemporaryDirectory(
    prefix: FilePath? = nil,
    _ test: @Sendable (FilePath) async throws -> Void,
) async throws {
    try await FileSystem.shared.withTemporaryDirectory(prefix: prefix) { _, path in
        // Foundation can shorten /private/var back to /var. Match native requests with realpath.
        let canonical = try Python::Staging.resolvedPath(path)
        try await test(canonical)
    }
}

func openTestOutput(at path: FilePath) throws -> FileDescriptor {
    try .open(
        path,
        .writeOnly,
        options: [.append, .create, .closeOnExec],
        permissions: .ownerReadWrite,
    )
}

func readText(at path: FilePath) async throws -> String {
    try await String(contentsOf: path, maximumSizeAllowed: .unlimited)
}

func expectFileType(
    _ type: _NIOFileSystem::FileType?,
    at path: FilePath,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    let info = try await FileSystem.shared.info(forFileAt: path)
    #expect(info?.type == type, "Unexpected file type at \(path)", sourceLocation: sourceLocation)
}

// MARK: - Failure assertions

extension Python::Session {
    @discardableResult
    nonisolated func requireFailure(
        evaluating source: String,
        filename: String? = nil,
        history: History.Entry? = .init(),
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws -> Python::Failure {
        try await #require(throws: Python::Failure.self, sourceLocation: sourceLocation) {
            try await evaluate(
                source,
                filename: filename,
                history: history,
            )
        }
    }
}

@discardableResult
func expectPythonFailure(
    _ kind: Python::Failure.Kind,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: () throws -> Void,
) throws -> Python::Failure {
    let exception = try #require(
        throws: Python::Failure.self,
        sourceLocation: sourceLocation,
    ) {
        try operation()
    }
    #expect(exception.kind == kind, sourceLocation: sourceLocation)
    return exception
}

@discardableResult
func expectPythonFailure(
    _ kind: Python::Failure.Kind,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ operation: () async throws -> Void,
) async throws -> Python::Failure {
    let exception = try await #require(
        throws: Python::Failure.self,
        sourceLocation: sourceLocation,
    ) {
        try await operation()
    }
    #expect(exception.kind == kind, sourceLocation: sourceLocation)
    return exception
}
