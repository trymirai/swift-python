//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

extension Environment.Publication {
    // A failed installation may only discard the inactive slot. The manifest rename
    // is the last throwing step, after which the caller can retire the previous slot.
    func publish(
        in paths: Runtime.Paths.Environment,
        replacingFiles resolution: Environment.Preparation.Resolution?,
        using service: PackageService,
        interruption: Interruption,
    ) async throws {
        let stagedPackages = resolution == nil ? nil : active.map(paths.packagesDirectory(for:))
        let stagedManifest = paths.stagedManifestFile
        defer { try? Staging.unlinkIfPresent(stagedManifest) }

        try await Staging.discardOnFailure(stagedPackages) {
            if let stagedPackages, let resolution {
                try await FileSystem.shared.removeItem(at: stagedPackages)
                try await WheelInstallation.stageFiles(
                    resolution,
                    into: stagedPackages,
                    interruption: interruption,
                )
            }

            try await ManifestFile.publishManifest(
                self,
                stagingAt: stagedManifest,
                to: paths.manifestFile,
                using: service,
                interruption: interruption,
            )
        }
    }

    static func read(
        in paths: Runtime.Paths.Environment,
        using service: PackageService,
        expectedABI: [String],
    ) async throws -> Self? {
        let publication = try await ManifestFile.readManifest(
            at: paths.manifestFile,
            using: service,
            as: Self.self,
        )
        guard let publication else {
            return nil
        }

        try await validatePublication(publication, in: paths, expectedABI: expectedABI)
        return publication
    }

    private static func validatePublication(
        _ publication: Self,
        in paths: Runtime.Paths.Environment,
        expectedABI: [String],
    ) async throws {
        guard publication.manifest.abi == expectedABI else {
            throw Failure(
                .valueError,
                message: "The environment was prepared for a different Python runtime",
            )
        }

        guard let active = publication.active else {
            return
        }

        let packages = paths.packagesDirectory(for: active)
        let info = try await FileSystem.shared.info(
            forFileAt: packages,
            infoAboutSymbolicLink: true,
        )
        guard info?.type == .directory else {
            throw Failure(
                .valueError,
                message: "The active package directory is missing or invalid",
            )
        }
    }
}
