//
//  Created by Anton Spivak
//

import Python
import SystemPackage
import Testing

@Test(.timeLimit(.minutes(1)))
func nativeFileOpensAcceptCustomOpenersAndDirectoryDescriptors() async throws {
    try await withTemporaryDirectory { directory in
        let readableName = "input.txt"
        try await "readable".write(toFileAt: directory.appending(readableName))

        let session = try await Python::Runtime().session()
        defer { await session.close() }

        try await session.set(directory.string, forKey: "directory")
        _ = try await session.evaluate(
            """
            import io, os
            from pathlib import Path

            base = os.path.realpath(directory)
            readable = Path(base, '\(readableName)')

            assert readable.read_text() == 'readable'
            with open(readable, opener=lambda path, flags: os.open(path, flags)) as f:
                assert isinstance(f, io.TextIOWrapper) and f.read() == 'readable'

            directory_fd = os.open(base, os.O_RDONLY | os.O_DIRECTORY)
            try:
                fd = os.open(b'\(readableName)', os.O_RDWR | os.O_APPEND, dir_fd=directory_fd)
                with io.FileIO(fd, 'rb') as f:
                    assert f.read() == b'readable'
            finally:
                os.close(directory_fd)
            """,
        )
    }
}

@Test(.timeLimit(.minutes(1)))
func hostStreamsAndPythonCanAppendToTheSameFile() async throws {
    try await withTemporaryDirectory { directory in
        let input = directory.appending("input.txt")
        let log = directory.appending("output.txt")
        try await "input\n".write(toFileAt: input)
        try await "previous\n".write(toFileAt: log)

        let runtime = try await Python::Runtime()
        let session = try await runtime.session(.source("print('startup')"))
        defer { await session.close() }

        let reader = try FileDescriptor.open(input, .readOnly)
        defer { try? reader.close() }
        let writer = try openTestOutput(at: log)
        defer { try? writer.close() }
        try await session.initialize(io: .init(stdout: writer))
        try await session.set(log.string, forKey: "log")
        let execution = try await session.evaluate(
            #"""
            import sys

            assert sys.stdin.read() == "input\n"
            print("stdout")
            _ = sys.stderr.buffer.write(b"stderr\n")
            sys.stderr.buffer.flush()

            with open(log, "a") as file:
                _ = file.write("file\n")
            """#,
            io: .init(stdin: reader, stdout: writer, stderr: writer),
        )

        #expect(execution.end == .finished)
        #expect(execution.output.stdout.isEmpty && execution.output.stderr.isEmpty)
        #expect(try await readText(at: log) == "previous\nstartup\nstdout\nstderr\nfile\n")
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func sessionCallsRestoreStreamsAfterPythonReturnsOrThrows(_ fail: Bool) async throws {
    let session = try await Python::Runtime().session(.source(noisyCallSource))
    defer { await session.close() }

    func callStreamFunction(_ name: String) async throws {
        try await session.enqueue { context in
            try context.object(name)().decode(as: Void.self)
        }
    }

    func callNoisy() async throws -> Int {
        try await callPythonFunction("noisy", in: session, arguments: [fail], as: Int.self)
    }

    try await callStreamFunction("remember_streams")

    if fail {
        let exception = try await expectPythonFailure(.exception(.valueError)) {
            _ = try await callNoisy()
        }
        #expect(exception.message == "native failure")
    } else {
        #expect(try await callNoisy() == 42)
    }

    try await callStreamFunction("check_streams")

    let execution = try await session.evaluate(#"""
    print("repl stdout")
    _ = sys.stderr.buffer.write(b"repl stderr\n")
    sys.stderr.buffer.flush()
    """#)
    #expect(execution.output.stdout == "repl stdout\n")
    #expect(execution.output.stderr == "repl stderr\n")
}

private let noisyCallSource = #"""
import asyncio
import sys

def remember_streams():
    global original_streams
    original_streams = (sys.stdin, sys.stdout, sys.stderr)

def check_streams():
    assert (sys.stdin, sys.stdout, sys.stderr) == original_streams

async def noisy(fail):
    print("native stdout", flush=True)
    sys.stderr.buffer.write(b"native stderr\n")
    sys.stderr.buffer.flush()
    assert sys.stdin.read() == ""

    await asyncio.sleep(0)
    print("after await", flush=True)

    if fail:
        raise ValueError("native failure")
    return 42
"""#
