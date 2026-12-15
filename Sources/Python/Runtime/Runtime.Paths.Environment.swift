//
//  Created by Anton Spivak
//

public import SystemPackage

// MARK: - Runtime.Paths.Environment

public extension Runtime.Paths {
    /// Paths for an environment or one shared dependency resolution.
    struct Environment: Sendable, Hashable {
        public let directory: FilePath

        public init(directory: FilePath) {
            self.directory = directory.lexicallyNormalized()
        }

        public var lockFile: FilePath {
            directory.appending("environment.lock")
        }

        public var manifestFile: FilePath {
            directory.appending("environment.json")
        }

        // A session holds an exclusive lease and can reuse one staging path.
        var stagedManifestFile: FilePath {
            directory.appending(".environment.json.tmp")
        }

        // Shared preparations can run in separate processes at the same time.
        func stagedManifestFile(identifier: String) -> FilePath {
            directory.appending(".environment-" + identifier + ".json.tmp")
        }

        var temporaryPackagesDirectory: FilePath {
            directory.appending(Runtime.Paths.sitePackagesName)
        }

        package func packagesDirectory(for slot: Slot) -> FilePath {
            directory.appending(Runtime.Paths.sitePackagesName + "-" + slot.rawValue)
        }
    }
}

// MARK: - Runtime.Paths.Environment.Slot

package extension Runtime.Paths.Environment {
    // Stage into the inactive directory before the manifest selects it.
    enum Slot: String, CaseIterable, Sendable {
        case a
        case b
    }
}

extension Runtime.Paths.Environment.Slot {
    var other: Self {
        self == .a ? .b : .a
    }
}
