//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

extension Environment {
    // Access is serialized by the owning session. The backing and its manifest
    // change together only after staging and publication have succeeded.
    final class Storage {
        private enum Backing: Sendable {
            case temporary(FilePath?)
            case persistent(Persistent)
        }

        private var backing: Backing = .temporary(nil)
        private(set) var manifest: Manifest?

        var paths: Runtime.Paths.Environment? {
            switch backing {
            case let .temporary(directory):
                directory.map { Runtime.Paths.Environment(directory: $0) }
            case let .persistent(storage):
                storage.paths
            }
        }

        var sitePackagesDirectory: FilePath? {
            guard manifest?.packages.isEmpty == false else {
                return nil
            }
            switch backing {
            case .temporary:
                return paths?.temporaryPackagesDirectory
            case let .persistent(storage):
                return storage.active.map(storage.paths.packagesDirectory(for:))
            }
        }

        func open(
            at root: FilePath,
            using service: PackageService,
            expectedABI: [String],
        ) async throws {
            let (storage, manifest) = try await Persistent.open(
                at: root,
                using: service,
                expectedABI: expectedABI,
            )
            self.backing = .persistent(storage)
            self.manifest = manifest
        }

        deinit {
            switch backing {
            case let .persistent(storage):
                Persistent.releaseLease(storage.lease)
            case let .temporary(directory):
                if let directory {
                    _ = Staging.startDiscarding(directory)
                }
            }
        }

        func takeCleanup() -> @Sendable () async -> Void {
            let previous = exchange(&backing, with: .temporary(nil))
            return {
                switch previous {
                case let .persistent(storage):
                    Persistent.releaseLease(storage.lease)
                case let .temporary(directory):
                    if let directory {
                        await Staging.discard(directory)
                    }
                }
            }
        }

        func save(
            _ next: Manifest,
            replacing previous: Manifest,
            resolution: Preparation.Resolution?,
            using service: PackageService,
            configuration: Configuration,
            interruption: Interruption,
        ) async throws {
            guard next != previous else {
                return
            }

            // A change to local requirements can leave all installed wheels intact.
            let replacement = next.hasSameWheels(as: previous) ? nil : resolution

            let obsolete: FilePath?
            switch backing {
            case var .persistent(storage):
                let publication = storage.publication(for: next, replacingFiles: replacement != nil)
                if storage.needsPublication(publication, replacing: manifest) {
                    try await publication.publish(
                        in: storage.paths,
                        replacingFiles: replacement,
                        using: service,
                        interruption: interruption,
                    )
                } else {
                    try interruption.seal()
                }
                obsolete = storage.active == publication.active ? nil : storage.active
                    .map(storage.paths.packagesDirectory(for:))
                storage.active = publication.active
                backing = .persistent(storage)
            case let .temporary(previous):
                if let replacement {
                    let staged = try await stageTemporary(
                        next,
                        resolution: replacement,
                        configuration: configuration,
                        interruption: interruption,
                    )
                    backing = .temporary(staged)
                    obsolete = previous
                } else {
                    try interruption.seal()
                    obsolete = nil
                }
            }
            manifest = next
            if let obsolete {
                await Staging.discard(obsolete)
            }
        }

        private func stageTemporary(
            _ next: Manifest,
            resolution: Preparation.Resolution,
            configuration: Configuration,
            interruption: Interruption,
        ) async throws -> FilePath? {
            let staged: FilePath? = if next.packages.isEmpty {
                nil
            } else {
                try await FileSystem.shared.createTemporaryDirectory(
                    template: configuration.paths.temporaryDirectoryTemplate,
                )
            }

            try await Staging.discardOnFailure(staged) {
                if let staged {
                    try await WheelInstallation.stagePackages(
                        resolution,
                        in: staged,
                        interruption: interruption,
                    )
                }
                try interruption.seal()
            }

            return staged
        }
    }
}
