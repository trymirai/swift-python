//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import Synchronization
import SystemPackage
import Testing

@Test(.timeLimit(.minutes(1)))
func sessionStandardIOPreservesInputAndHonorsPerOperationFiles() async throws {
    try await withTemporaryDirectory { root in
        let input = try FileDescriptor.pipe()
        try input.writeEnd.closeAfter {
            _ = try input.writeEnd.writeAll("one\ntwo\nthree\nfour\n".utf8)
        }
        let output = root.appending("stdout")
        let errors = root.appending("stderr")
        let override = root.appending("override")
        let otherInput = root.appending("input")
        try await "other\n".write(toFileAt: otherInput)
        try await "".write(toFileAt: output)
        try await "".write(toFileAt: errors)

        let runtime = try await Python::Runtime()
        let session: Python::Session
        do {
            defer { try? input.readEnd.close() }
            let stdout = try FileDescriptor.open(output, .writeOnly)
            defer { try? stdout.close() }
            let stderr = try FileDescriptor.open(errors, .writeOnly)
            defer { try? stderr.close() }
            session = try await runtime.session(
                .source("""
                import logging, os, sys
                for stream in (sys.stdin, sys.stdout, sys.stderr):
                    assert not os.get_inheritable(stream.fileno())
                    assert stream.isatty() == os.isatty(stream.fileno())
                print(input("first> "))
                logger = logging.getLogger("host")
                logger.addHandler(logging.StreamHandler())

                async def respond():
                    logger.warning("calling")
                    print(sys.stdin.readline().strip())
                    return 42

                def direct():
                    sys.stdout.buffer.write(sys.stdin.readline().encode())
                """),
                io: .init(stdin: input.readEnd, stdout: stdout, stderr: stderr),
            )
        }
        defer { await session.close() }

        try await session.initialize()
        #expect(await session.startupOutput?.stdout == "")
        let reader = try FileDescriptor.open(otherInput, .readOnly)
        defer { try? reader.close() }
        let writer = try openTestOutput(at: override)
        defer { try? writer.close() }
        let streamed = Mutex("")
        let block = try await session.evaluate(
            "print(input()); logger.warning('redirected')",
            io: .init(stdin: reader, stdout: writer),
        ) { stream, text in
            if stream == .stdout {
                streamed.withLock { $0 += text }
            }
        }
        #expect(block.output.stdout.isEmpty && block.output.stderr.isEmpty)
        #expect(streamed.withLock { $0 } == "other\n")
        #expect(try await readText(at: override) == "other\n")

        let result = try await callPythonFunction("respond", in: session, as: Int.self)
        #expect(result == 42)
        try await session.enqueue { try $0.object("direct")().decode(as: Void.self) }
        let last = try await session.evaluate(#"""
        print(input())
        assert not sys.stdin.read()
        _ = sys.stdout.buffer.write(b"\x00\xff")
        """#)
        #expect(last.output.stdout.isEmpty)
        let bytes = Array("first> one\ntwo\nthree\nfour\n".utf8) + [0, 255]
        #expect(try await readOutput(at: output) == bytes)
        #expect(try await readText(at: errors) == "calling\n")
    }
}

@Test
func omittedStandardIOAndExplicitlyEmptyStreamsDiffer() async throws {
    let runtime = try await Python::Runtime()
    let captured = try await runtime.session(io: nil)
    defer { await captured.close() }
    try await expectStdout("captured\n", from: "print('captured')", in: captured)

    let quiet = try await runtime.session(io: .init())
    defer { await quiet.close() }
    let block = try await quiet.evaluate("""
    import sys
    assert sys.stdin.readline() == ""
    print("ignored")
    print("ignored", file=sys.stderr)
    """)
    #expect(block.output.stdout.isEmpty && block.output.stderr.isEmpty)
}

@Test
func sessionStandardIOKeepsOriginalsOpenAndSurvivesReset() async throws {
    try await ProjectFixture.withFixture { fixture in
        let path = fixture.root.appending("log")
        try await "previous".write(toFileAt: path)
        let file = try FileDescriptor.open(path, .writeOnly)
        defer { try? file.close() }
        let resources = try await fixture.prepareResources()
        let session = try await fixture.runtime.session(
            resources,
            module: ProjectFixture.projectModule,
            io: .init(stdout: file),
        )
        try await withSession(session) { session in
            try await session.initialize()
            try await session.reset()
            try await session.initialize()
        }
        _ = try file.writeAll("host\n".utf8)
        #expect(try await readText(at: path) == "ready\nready\nhost\n")
    }
}

@Test(.timeLimit(.minutes(1)), arguments: ["input('ready')", "print('ready'); sys.stdin.read()"])
func sessionStandardIOInterruptsBlockedReads(_ code: String) async throws {
    let input = try FileDescriptor.pipe()
    defer { try? input.readEnd.close() }
    defer { try? input.writeEnd.close() }
    let session = try await Python::Runtime().session(
        .source("import sys"),
        io: .init(stdin: input.readEnd),
    )
    defer { await session.close() }

    let execution = try await runUntilInterrupted(
        code,
        in: session,
        afterOutput: "ready",
        delay: .milliseconds(50),
    )
    #expect(execution.end == .stopped)
    _ = try input.writeEnd.writeAll("next\n".utf8)
    _ = try await session.evaluate("assert input() == 'next'")
}

@Test
func lazyStartupKeepsItsStreamsSeparateFromEvaluation() async throws {
    try await withTemporaryDirectory { directory in
        let input = directory.appending("input")
        let output = directory.appending("output")
        try await "block input\n".write(toFileAt: input)

        let streamed = Mutex("")
        let runtime = try await Python::Runtime()
        let session = try await runtime.session(.source("""
        import sys
        assert sys.stdin.read() == ""
        print("startup")
        """))
        try await withSession(session) { session in
            await #expect(throws: Errno.badFileDescriptor) {
                try await session.evaluate("pass", io: .init(stdout: .init(rawValue: -1)))
            }
            #expect(await session.startupOutput == nil)

            let reader = try FileDescriptor.open(input, .readOnly)
            defer { try? reader.close() }
            let writer = try openTestOutput(at: output)
            defer { try? writer.close() }
            _ = try await session.evaluate(
                "print(input())",
                io: .init(stdin: reader, stdout: writer),
            ) { _, text in
                streamed.withLock { $0 += text }
            }
            #expect(await session.startupOutput?.stdout == "startup\n")
            #expect(streamed.withLock { $0 } == "block input\n")
            #expect(try await readOutput(at: output) == Array("block input\n".utf8))
        }
    }
}

@Test
func fileBackedStreamsAppendAndReadFromOffsets() async throws {
    try await withTemporaryDirectory { root in
        let input = root.appending("stdin")
        let stdout = root.appending("stdout.log")
        let stderr = root.appending("stderr.log")
        let startup = root.appending("startup.log")

        let messageWidth = 2048
        try await "input from file\n".write(toFileAt: input)

        let reader = try FileDescriptor.open(input, .readOnly)
        defer { try? reader.close() }
        let output = try openTestOutput(at: stdout)
        defer { try? output.close() }
        let errors = try openTestOutput(at: stderr)
        defer { try? errors.close() }
        let initial = try openTestOutput(at: startup)
        defer { try? initial.close() }
        let io = Python::Session.StandardIO(stdin: reader, stdout: output, stderr: errors)

        let runtime = try await Python::Runtime()
        let session = try await runtime.session(.source("print('initialized')"))
        defer { await session.close() }

        try await session.initialize(io: .init(stdout: initial))
        #expect(await session.startupOutput?.stdout == "")
        #expect(try await readOutput(at: startup) == Array("initialized\n".utf8))

        func evaluateWithFiles(_ source: String) async throws {
            let execution = try await session.evaluate(source, io: io)
            #expect(execution.output.stdout.isEmpty)
            #expect(execution.output.stderr.isEmpty)
        }

        try await evaluateWithFiles(#"""
        import logging, sys

        print(input())
        _ = sys.stdout.buffer.write(b"\x00\xff")
        sys.stdout.flush()
        print("HEAD" + "x" * \#(messageWidth) + "TAIL")

        logger = logging.getLogger("streams-test")
        logger.addHandler(logging.StreamHandler(sys.stderr))
        logger.warning("first diagnostic")
        """#)

        let firstBytes = try await readOutput(at: stdout)
        let text = "HEAD" + String(repeating: "x", count: messageWidth) + "TAIL\n"
        let expectedBytes = Array("input from file\n".utf8) + [0x00, 0xFF] + Array(text.utf8)
        #expect(firstBytes == expectedBytes)
        #expect(try await readOutput(at: stderr) == Array("first diagnostic\n".utf8))

        try await evaluateWithFiles("print('next'); logger.warning('second diagnostic')")

        let appended = try await readOutput(at: stdout, from: Int64(firstBytes.count))
        #expect(appended == Array("next\n".utf8))
        let diagnostics = try await readOutput(at: stderr)
        #expect(diagnostics == Array("first diagnostic\nsecond diagnostic\n".utf8))
    }
}

@Test
func fileBackedStreamsUseHostFileAccess() async throws {
    try await withTemporaryDirectory { root in
        let stdout = root.appending("stdout.log")
        let runtime = try await Python::Runtime()
        let session = try await runtime.session()
        defer { await session.close() }

        let writer = try openTestOutput(at: stdout)
        defer { try? writer.close() }
        let io = Python::Session.StandardIO(stdout: writer)
        _ = try await session.evaluate(
            """
            import builtins, io

            def managed_open(*args, **kwargs):
                raise PermissionError("managed file access")

            builtins.open = io.open = managed_open
            """,
            io: io,
        )

        _ = try await session.evaluate(
            """
            print("host stream")
            try:
                open("/unapproved")
            except PermissionError:
                pass
            else:
                raise AssertionError("The user file adapter was bypassed")
            """,
            io: io,
        )
        #expect(try await readOutput(at: stdout) == Array("host stream\n".utf8))
    }
}

@Test
func outputAndTracebackReachHostDescriptorsOnFailure() async throws {
    try await withTemporaryDirectory { root in
        let stdout = root.appending("stdout.log")
        let stderr = root.appending("stderr.log")
        let output = try openTestOutput(at: stdout)
        defer { try? output.close() }
        let errors = try openTestOutput(at: stderr)
        defer { try? errors.close() }
        let streamed = Mutex("")
        let runtime = try await Python::Runtime()
        let session = try await runtime.session()
        defer { await session.close() }

        let error = try await #require(throws: Python::Failure.self) {
            try await session.evaluate(
                """
                import sys
                print('before failure')
                print('diagnostic', file=sys.stderr)
                raise ValueError('failure')
                """,
                io: .init(stdout: output, stderr: errors),
            ) { stream, text in
                if stream == .stderr {
                    streamed.withLock { $0 += text }
                }
            }
        }
        #expect(error.output?.stdout.isEmpty == true)
        #expect(error.output?.stderr.isEmpty == true)
        #expect(error.traceback?.contains("ValueError: failure") == true)
        let diagnostics = "diagnostic\n" + (try #require(error.traceback))
        #expect(try await readOutput(at: stderr) == Array(diagnostics.utf8))
        #expect(streamed.withLock { $0 } == diagnostics)
        #expect(try await readOutput(at: stdout) == Array("before failure\n".utf8))
    }
}

@Test
func capturedStreamsRecoverAfterCloseAndReadEOFWithoutInput() async throws {
    let runtime = try await Python::Runtime()
    let session = try await runtime.session()
    defer { await session.close() }

    let captured = try await session.evaluate("""
    import sys
    print('x' * 131072)
    sys.stdout.close()
    """)
    #expect(captured.output.stdout == String(repeating: "x", count: 131_072) + "\n")
    try await expectStdout("'alive'\n", from: "'alive'", in: session)
    await #expect(
        performing: {
            try await session.evaluate("sys.stderr.close(); input()")
        },
        throws: { error in
            (error as? Python::Failure)?.traceback?.contains("EOFError") == true
        },
    )
}

@Test(.timeLimit(.minutes(1)))
func readStreamsDuringExecution() async throws {
    try await withTemporaryDirectory { root in
        let pause = ExecutionPause()
        let session = try await Python::Runtime().session(moduleDefinitions: [pause.module()])
        defer { await session.close() }

        let stdout = root.appending("stdout.log")
        let writer = try openTestOutput(at: stdout)
        defer { try? writer.close() }
        let evaluation = try await pause.runUntilPaused {
            try await session.evaluate(
                """
                import host
                print("ready", flush=True)
                await host.wait()
                print("finished")
                """,
                io: .init(stdout: writer),
            )
        }
        defer { evaluation.cancel() }

        #expect(session.isRunning)
        let prefix = try await readOutput(at: stdout)
        #expect(prefix == Array("ready\n".utf8))

        pause.resume()
        #expect(try await evaluation.value.output.stdout.isEmpty)
        let suffix = try await readOutput(at: stdout, from: Int64(prefix.count))
        #expect(suffix == Array("finished\n".utf8))
    }
}

@Test(.timeLimit(.minutes(1)))
func resumedPythonTasksCannotBorrowTheNextOperationsStreams() async throws {
    try await withTemporaryDirectory { root in
        let input = root.appending("input")
        let output = root.appending("output")
        try await "current input\n".write(toFileAt: input)

        let session = try await Python::Runtime().session()
        defer { await session.close() }

        try await session.set(input.string, forKey: "path")
        _ = try await session.evaluate("""
        import asyncio, sys
        gate = asyncio.get_running_loop().create_future()

        async def previous():
            await gate
            sys.stdout.buffer.write(b"old")
            print("old", file=sys.stderr)
            assert sys.stdin.readline() == "" and sys.stdin.buffer.read() == b""

        task = asyncio.create_task(previous())
        await asyncio.sleep(0)
        """)

        let reader = try FileDescriptor.open(input, .readOnly)
        defer { try? reader.close() }
        let writer = try openTestOutput(at: output)
        defer { try? writer.close() }
        _ = try await session.evaluate("""
        gate.set_result(None)
        await task
        with open(path) as stream:
            assert stream.read() == "current input\\n"
        print(input())
        """, io: .init(stdin: reader, stdout: writer, stderr: writer))
        #expect(try await readOutput(at: output) == Array("current input\n".utf8))
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func endingAGenerationDrainsItsTasksAndAsyncGenerators(reset: Bool) async throws {
    try await withTemporaryDirectory { root in
        let log = root.appending("shutdown")
        let session = try await Python::Runtime().session()
        defer { await session.close() }
        try await session.set(log.string, forKey: "log_path")
        _ = try await session.evaluate("""
        import asyncio
        log = open(log_path, "w", buffering=1)

        async def numbers():
            try:
                yield 1
                yield 2
            finally:
                log.write("generator closed\\n")

        async def wait():
            try:
                await asyncio.get_running_loop().create_future()
            finally:
                log.write("task cancelled\\n")

        pending = asyncio.create_task(wait())
        values = numbers()
        assert await anext(values) == 1
        """)
        _ = try await session.evaluate("assert await anext(values) == 2")

        if reset {
            try await session.reset()
        } else {
            await session.close()
        }

        let events = try await readText(at: log).split(separator: "\n").sorted()
        #expect(events == ["generator closed", "task cancelled"])
    }
}

private func readOutput(at path: FilePath, from offset: Int64 = 0) async throws -> [UInt8] {
    try await FileSystem.shared.withFileHandle(forReadingAt: path) { handle in
        let bytes = try await handle.readChunk(
            fromAbsoluteOffset: offset,
            length: .bytes(64 * 1024),
        )
        return Array(bytes.readableBytesView)
    }
}
