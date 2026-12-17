//
//  Created by Anton Spivak
//

public import SystemPackage

#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#endif

// MARK: - Session.StandardIO

public extension Session {
    /// Host descriptors for Python's standard streams for a session or one operation.
    ///
    /// Keep descriptors open until the accepting call returns. SwiftPython closes
    /// only its duplicates, which share file offsets with the originals. Use a single
    /// reader for stdin and drain output pipes while Python runs.
    /// A missing input reads EOF and missing outputs discard writes. Omitting the
    /// entire configuration preserves the default capture behavior.
    struct StandardIO: Sendable {
        public let stdin: FileDescriptor?
        public let stdout: FileDescriptor?
        public let stderr: FileDescriptor?

        public init(
            stdin: FileDescriptor? = nil,
            stdout: FileDescriptor? = nil,
            stderr: FileDescriptor? = nil,
        ) {
            self.stdin = stdin
            self.stdout = stdout
            self.stderr = stderr
        }
    }
}

// MARK: - Session.StandardIO.Descriptors

extension Session.StandardIO {
    final class Descriptors: Sendable {
        let numbers: [String: Int32]

        init(_ io: Session.StandardIO) throws {
            var numbers = [String: Int32]()
            do {
                numbers["stdin"] = try io.stdin.map(Self.duplicate)
                numbers["stdout"] = try io.stdout.map(Self.duplicate)
                numbers["stderr"] = try io.stderr.map(Self.duplicate)
            } catch {
                Self.close(numbers)
                throw error
            }
            self.numbers = numbers
        }

        deinit {
            Self.close(numbers)
        }

        private static func duplicate(_ source: FileDescriptor) throws -> Int32 {
            // Keep the copies out of subprocesses and the process's standard slots.
            let descriptor = fcntl(source.rawValue, F_DUPFD_CLOEXEC, 3)
            guard descriptor >= 0 else {
                throw Errno(rawValue: errno)
            }
            return descriptor
        }

        private static func close(_ numbers: [String: Int32]) {
            for number in numbers.values {
                try? FileDescriptor(rawValue: number).close()
            }
        }
    }
}
