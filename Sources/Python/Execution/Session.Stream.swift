//
//  Created by Anton Spivak
//

internal import SystemPackage

// MARK: - Session.Stream

public extension Session {
    /// A source or standard stream file target for one execution.
    enum Stream: String, Hashable, Sendable {
        /// Saves recorded input to a new file instead of memory. The parent directory must exist.
        /// Eviction removes the file. Closing the session leaves retained files in place.
        case source

        case stdin
        case stdout
        case stderr
    }
}

// MARK: - Session.Stream.Descriptors

extension Session.Stream {
    // Active callbacks retain their streams until every Python access has finished.
    final class Descriptors: Sendable {
        private let files: [String: FileDescriptor]

        var numbers: [String: Int32] {
            files.mapValues(\.rawValue)
        }

        init(_ paths: [Session.Stream: Runtime.Path]) throws {
            var files = [String: FileDescriptor]()
            do {
                for stream in [Session.Stream.stdout, .stderr, .stdin] {
                    guard let path = paths[stream]?.file else {
                        continue
                    }

                    files[stream.rawValue] = try Self.open(stream, at: path)
                }
            } catch {
                Self.close(files)
                throw error
            }

            self.files = files
        }

        deinit {
            Self.close(files)
        }

        private static func open(
            _ stream: Session.Stream,
            at path: FilePath,
        ) throws -> FileDescriptor {
            if stream == .stdin {
                return try .open(path, .readOnly, options: .closeOnExec)
            }
            return try .open(
                path,
                .writeOnly,
                options: [.append, .create, .closeOnExec],
                permissions: .init(rawValue: 0o666),
            )
        }

        private static func close(_ files: [String: FileDescriptor]) {
            for descriptor in files.values {
                try? descriptor.close()
            }
        }
    }
}
