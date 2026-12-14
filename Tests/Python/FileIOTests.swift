//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import SystemPackage
import Testing

@Test
func importPathsDoNotRestrictFilesystemAccess() async throws {
    try await withTemporaryDirectory { root in
        let modules = root.appending("modules")
        let data = root.appending("data")
        try await FileSystem.shared.createDirectory(at: modules, withIntermediateDirectories: false)
        try await "original".write(toFileAt: data)
        try await FileSystem.shared.createSymbolicLink(
            at: modules.appending("link"),
            withDestination: data,
        )

        let session = try await Python::Runtime().session(importPaths: [modules.string])
        defer { await session.close() }

        try await session.set(modules.string, forKey: "modules")
        _ = try await session.evaluate("""
        from pathlib import Path

        link = Path(modules) / "link"
        assert link.read_text() == "original"
        assert link.resolve().read_text() == "original"
        _ = link.write_text("changed")
        """)

        try await session.replaceImportPaths([])
        _ = try await session.evaluate("assert link.read_text() == 'changed'")
        #expect(try await readText(at: data) == "changed")
    }
}

@Test
func sessionUsesNativeFilesAndHostDescriptors() async throws {
    try await withTemporaryDirectory { root in
        let data = root.appending("source")
        try await "original".write(toFileAt: data)
        let host = try FileDescriptor.open(data, .readWrite)
        defer { try? host.close() }

        let session = try await Python::Runtime().session()
        defer { await session.close() }

        try await session.set(data.string, forKey: "source")
        try await session.set(Int(host.rawValue), forKey: "host")
        _ = try await session.evaluate("""
        import os, stat, sys
        from pathlib import Path

        seen = []
        sys.addaudithook(lambda event, args: seen.append(event) if event == "os.chmod" else None)

        path = Path(source)
        path.chmod(0o600)
        assert "os.chmod" in seen
        assert stat.S_IMODE(path.stat().st_mode) == 0o600

        assert os.path.samestat(os.fstat(host), path.stat())
        with open(host, "rb", closefd=False) as stream:
            assert stream.read() == b"original"
        with os.fdopen(os.dup(host), "wb") as stream:
            assert stream.seek(0) == 0
            stream.truncate()
            assert stream.write(b"changed") == 7
        os.fsync(host)

        link = path.with_name("link")
        link.symlink_to(path)
        assert link.read_text() == "changed"
        link.unlink()
        """)
        #expect(try await readText(at: data) == "changed")
    }
}

@Test(.timeLimit(.minutes(1)))
func failedEvaluationPreservesActualFileIOState() async throws {
    try await withTemporaryDirectory { root in
        let path = root.appending("data")
        try await "abcd".write(toFileAt: path)

        let runtime = try await Python::Runtime()
        let session = try await runtime.session(directory: root.string)
        defer { await session.close() }

        try await session.set(path.string, forKey: "path")
        _ = try await session.evaluate("""
        import io

        file = io.FileIO(path)
        alias = file
        identity = id(file)
        assert file.read(1) == b'a'
        """)

        try await session.requireFailure(evaluating: """
        assert file.read(1) == b'b'
        raise ValueError('read remains')
        """)
        #expect(try await session.evaluate("assert file.read(1) == b'c'").end == .finished)

        try await session.requireFailure(evaluating: """
        file.close()
        replacement = io.FileIO(path)
        del file
        raise ValueError('close remains')
        """)

        let result = try await session.evaluate("""
        assert 'file' not in globals() and alias.closed
        assert id(alias) == identity
        assert replacement.read() == b'abcd'
        replacement.close()
        """)
        #expect(result.end == .finished)
        #expect(try await readText(at: path) == "abcd")
    }
}
