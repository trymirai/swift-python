//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

struct SharedPreparation {
    static func prepare(
        project: Runtime.Path,
        in directory: Runtime.Path,
        packages: [Runtime.PackageSource.Resolved],
        using packaging: PackageService.Lazy,
        update: Bool,
    ) async throws -> Runtime.ProjectResources {
        let (service, configuration, sources) = try await packaging.open(
            project: project,
            packages: packages,
        )
        let baseSources = sources.map(\.source)

        return try await service.withSharedPreparation { interruption in
            let preparation = SharedPreparation(
                service: service,
                configuration: configuration,
                interruption: interruption,
            )
            return try await preparation.prepare(
                project: project,
                in: directory.file,
                baseSources: baseSources,
                update: update,
            )
        }
    }

    let service: PackageService
    let configuration: Environment.Configuration
    let interruption: Interruption

    func prepare(
        project: Runtime.Path,
        in directory: FilePath,
        baseSources: [Runtime.PackageSource],
        update: Bool,
    ) async throws -> Runtime.ProjectResources {
        let requirements = try await service.projectRequirements(
            at: project,
            interruption: interruption,
        )
        let fingerprint = try await request(
            .resolutionFingerprint(requirements: requirements, base: configuration.base),
        )
        let paths = Runtime.Paths.preparation(in: directory, fingerprint: fingerprint)

        let sitePackages = try await preparePackages(
            at: paths,
            fingerprint: fingerprint,
            requirements: requirements,
            update: update,
        )

        var sources = baseSources
        if let sitePackages {
            // The resolved versions take precedence over the project's own sources.
            sources.insert(.directory(sitePackages.string), at: 0)
        }
        return Runtime.ProjectResources(
            project: project,
            requirements: requirements,
            abi: configuration.abi,
            sources: sources,
            fingerprint: fingerprint,
            paths: paths,
        )
    }

    private func preparePackages(
        at paths: Runtime.Paths.Environment,
        fingerprint: String,
        requirements: [String],
        update: Bool,
    ) async throws -> FilePath? {
        let previous = try await loadManifest(at: paths.manifestFile, fingerprint: fingerprint)
        let (manifest, sitePackages) = try await resolve(
            requirements: requirements,
            previous: previous,
            update: update,
        )
        if previous != manifest {
            try await publish(manifest, at: paths)
        }
        return sitePackages
    }

    private func request<Reply: Decodable & Sendable>(
        _ request: PackageService.Request<Reply>,
    ) async throws -> Reply {
        try await service.request(request, interruption: interruption)
    }

    private func resolve(
        requirements: [String],
        previous: Environment.Manifest?,
        update: Bool,
    ) async throws -> (manifest: Environment.Manifest, sitePackages: FilePath?) {
        let installed = previous?.packages ?? [:]
        let cached = try await packagesDirectory(for: installed)

        // A missing directory forces a rebuild from the saved wheel records.
        var fingerprint = previous?.fingerprint
        if let cached, try await !hasEnvironmentDirectory(at: cached) {
            fingerprint = nil
        }

        let preparation = try await request(.prepare(
            requirements: requirements,
            base: configuration.base,
            installed: installed,
            fingerprint: fingerprint,
            update: update,
        ))

        switch preparation {
        case .unchanged:
            guard let previous else {
                throw Failure("A shared preparation returned no package records.")
            }
            return (previous, cached)
        case let .resolved(resolution):
            return try await assemble(resolution)
        case .requiresReset:
            throw Failure("Shared dependency preparation unexpectedly requires a reset.")
        }
    }

    private func assemble(
        _ resolution: Environment.Preparation.Resolution,
    ) async throws -> (manifest: Environment.Manifest, sitePackages: FilePath?) {
        let manifest = Environment.Manifest(abi: configuration.abi).updating(
            local: [:],
            resolution: resolution,
        )
        let sitePackages = try await packagesDirectory(for: manifest.packages)
        if let sitePackages {
            try await stageFiles(resolution, at: sitePackages)
        }
        return (manifest, sitePackages)
    }

    // MARK: Shared package files

    private func packagesDirectory(
        for packages: [String: Environment.InstalledPackage],
    ) async throws -> FilePath? {
        guard !packages.isEmpty else {
            return nil
        }

        let digest = try await request(.packageFingerprint(packages))
        return configuration.paths.environmentPackagesDirectory(digest: digest)
    }

    private func stageFiles(
        _ resolution: Environment.Preparation.Resolution,
        at sitePackages: FilePath,
    ) async throws {
        guard try await !hasEnvironmentDirectory(at: sitePackages) else {
            return
        }

        let target = sitePackages.removingLastComponent()
        let staged = configuration.paths.environmentStagingDirectory(
            identifier: Staging.identifier(),
        )
        defer { await Staging.discard(staged) }

        try await WheelInstallation.stagePackages(
            resolution,
            in: staged,
            interruption: interruption,
        )
        try interruption.check()

        do {
            try await FileSystem.shared.moveItem(at: staged, to: target)
        } catch let error as FileSystemError {
            // Another runtime may have published the same immutable wheel set.
            guard try await hasEnvironmentDirectory(at: sitePackages) else {
                throw error
            }
        }
    }

    private func hasEnvironmentDirectory(at path: FilePath) async throws -> Bool {
        try await FileSystem.shared.info(forFileAt: path)?.type == .directory
    }

    // MARK: Manifest validation and publication

    private func loadManifest(
        at file: FilePath,
        fingerprint: String,
    ) async throws -> Environment.Manifest? {
        let manifest = try await ManifestFile.readManifest(
            at: file,
            using: service,
            as: Environment.Manifest.self,
        )
        guard let manifest else {
            return nil
        }

        guard
            manifest.abi == configuration.abi,
            manifest.fingerprint == fingerprint,
            manifest.local.isEmpty
        else {
            throw Failure("Invalid shared package preparation: \(file)")
        }
        return manifest
    }

    private func publish(
        _ manifest: Environment.Manifest,
        at paths: Runtime.Paths.Environment,
    ) async throws {
        try await Staging.createDirectory(at: paths.directory)

        let staged = paths.stagedManifestFile(identifier: Staging.identifier())
        defer { try? Staging.unlinkIfPresent(staged) }

        try await ManifestFile.publishManifest(
            manifest,
            stagingAt: staged,
            to: paths.manifestFile,
            using: service,
            interruption: interruption,
        )
    }
}
