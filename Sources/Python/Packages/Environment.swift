//
//  Created by Anton Spivak
//

internal import SystemPackage

// MARK: - Environment

// The owning session serializes access after preparation. The lease survives interpreter resets.
final class Environment {
    private let directory: Runtime.Path?
    let projectDirectory: Runtime.Path?

    let requirements: [String]
    private let sessionPackages: [Runtime.PackageSource.Resolved]

    private let packaging: PackageService.Lazy
    private var resolved: (service: PackageService, configuration: Configuration)?

    let storage: Storage = .init()

    var manifest: Manifest? {
        storage.manifest
    }

    var needsPreparation: Bool {
        if directory != nil || projectDirectory != nil {
            return true
        }
        return !requirements.isEmpty || !sessionPackages.isEmpty || !packaging.packages.isEmpty
    }

    var paths: Runtime.Paths.Environment? {
        storage.paths ?? directory.map { Runtime.Paths.Environment(directory: $0.file) }
    }

    func packageSources() throws -> [Runtime.Path] {
        var sources = resolved?.configuration.packageDirectories ?? []
        if let local = storage.sitePackagesDirectory {
            sources.insert(try Runtime.Path(local), at: 0)
        }
        return sources
    }

    init(
        directory: Runtime.Path?,
        projectDirectory: Runtime.Path?,
        requirements: [String],
        sessionPackages: [Runtime.PackageSource.Resolved],
        packaging: PackageService.Lazy,
    ) {
        self.directory = directory
        self.projectDirectory = projectDirectory

        self.requirements = requirements
        self.sessionPackages = sessionPackages

        self.packaging = packaging
    }

    // MARK: Session packages

    func open() async throws -> (PackageService, Configuration) {
        if let resolved {
            try Task.checkCancellation()
            return resolved
        }

        let (service, configuration, _) = try await packaging.open(
            project: projectDirectory,
            packages: sessionPackages,
        )

        if let root = directory?.file {
            try await storage.open(at: root, using: service, expectedABI: configuration.abi)
        }

        resolved = (service, configuration)
        return (service, configuration)
    }

    func installed() async throws -> [String: String] {
        guard needsPreparation || manifest != nil else {
            return [:]
        }

        let (_, configuration) = try await open()

        let localVersions = manifest?.packages.mapValues(\.version) ?? [:]
        return configuration.base.mapValues(\.version).merging(localVersions) { _, local in local }
    }

    // Transfer cleanup to the session so it can close Python before releasing the lease.
    func takeCleanup() -> @Sendable () async -> Void {
        resolved = nil
        return storage.takeCleanup()
    }

    func close() async {
        let cleanup = takeCleanup()
        await cleanup()
    }
}
