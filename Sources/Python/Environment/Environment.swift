//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

#if canImport(Darwin)
internal import Darwin
#elseif canImport(Glibc)
internal import Glibc
#elseif canImport(Musl)
internal import Musl
#endif

// MARK: - Environment

// The owning session serializes access after preparation. The lease survives interpreter resets.
final class Environment {
    private let directory: Runtime.Path?
    let projectDirectory: Runtime.Path?

    let requirements: [String]
    private let sessionPackages: [Runtime.PackageSource.Resolved]

    private let packaging: Service.Lazy
    private var resolved: (service: Service, configuration: Configuration)?

    // Persistent environments hold a lease. Temporary ones own the directory itself.
    private var storage: Storage?
    private var temporary: FilePath?
    private(set) var manifest: Manifest?

    var needsPreparation: Bool {
        if directory != nil || projectDirectory != nil {
            return true
        }
        return !requirements.isEmpty || !sessionPackages.isEmpty || !packaging.packages.isEmpty
    }

    var paths: Runtime.Paths.Environment? {
        if let storage {
            return storage.paths
        }

        return (directory?.file ?? temporary).map { Runtime.Paths.Environment(directory: $0) }
    }

    func packageSources() throws -> [Runtime.Path] {
        var sources = resolved?.configuration.packageDirectories ?? []
        if let local = sitePackagesDirectory {
            sources.insert(try Runtime.Path(local), at: 0)
        }
        return sources
    }

    private var sitePackagesDirectory: FilePath? {
        guard manifest?.packages.isEmpty == false else {
            return nil
        }

        if let storage {
            return storage.active.map { storage.paths.packagesDirectory(for: $0) }
        }
        return temporary.map { Runtime.Paths.Environment(directory: $0).temporaryPackagesDirectory }
    }

    init(
        directory: Runtime.Path?,
        projectDirectory: Runtime.Path?,
        requirements: [String],
        sessionPackages: [Runtime.PackageSource.Resolved],
        packaging: Service.Lazy,
    ) {
        self.directory = directory
        self.projectDirectory = projectDirectory

        self.requirements = requirements
        self.sessionPackages = sessionPackages

        self.packaging = packaging
    }

    deinit {
        Self.releaseLease(storage?.lease)
        if let temporary {
            _ = Self.startDiscarding(temporary)
        }
    }

    // MARK: Session packages

    func open() async throws -> (Service, Configuration) {
        if let resolved {
            try Task.checkCancellation()
            return resolved
        }

        let (service, configuration, _) = try await packaging.open(
            project: projectDirectory,
            packages: sessionPackages,
        )

        if let root = directory?.file {
            let (storage, manifest) = try await Self.openStorage(
                at: root,
                using: service,
                expectedABI: configuration.abi,
            )
            self.manifest = manifest
            self.storage = storage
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
        let lease = storage?.lease
        let directory = exchange(&temporary, with: nil)
        storage = nil
        resolved = nil

        return {
            Self.releaseLease(lease)
            if let directory {
                await Self.discard(directory)
            }
        }
    }

    func close() async {
        let cleanup = takeCleanup()
        await cleanup()
    }
}

// MARK: Environment + Package publication

extension Environment {
    func save(
        _ next: Manifest,
        replacing previous: Manifest,
        resolution: Preparation.Resolution?,
        using service: Service,
        configuration: Configuration,
        interruption: Interruption,
    ) async throws {
        guard next != previous else {
            return
        }

        // A change to local requirements can leave all installed wheels intact.
        let replacement = next.hasSameWheels(as: previous) ? nil : resolution
        if let storage {
            try await savePersistent(
                next,
                replacingFiles: replacement,
                in: storage,
                using: service,
                interruption: interruption,
            )
        } else {
            try await saveTemporary(
                next,
                replacingFiles: replacement,
                configuration: configuration,
                interruption: interruption,
            )
        }
    }

    private func savePersistent(
        _ next: Manifest,
        replacingFiles resolution: Preparation.Resolution?,
        in storage: Storage,
        using service: Service,
        interruption: Interruption,
    ) async throws {
        let publication = storage.publication(for: next, replacingFiles: resolution != nil)

        guard storage.needsPublication(publication, replacing: manifest) else {
            try saveManifestInMemory(next, interruption: interruption)
            return
        }

        let paths = storage.paths
        let previousSlot = storage.active
        let nextSlot = publication.active

        let stagedPackages = resolution == nil ? nil : nextSlot.map(paths.packagesDirectory(for:))
        let stagedManifest = paths.stagedManifestFile
        defer { try? Self.unlinkIfPresent(stagedManifest) }

        try await Self.discardOnFailure(stagedPackages) {
            if let stagedPackages, let resolution {
                try await FileSystem.shared.removeItem(at: stagedPackages)
                try await Self.stageFiles(
                    resolution,
                    into: stagedPackages,
                    interruption: interruption,
                )
            }

            try await Self.publishManifest(
                publication,
                stagingAt: stagedManifest,
                to: paths.manifestFile,
                using: service,
                interruption: interruption,
            )
        }

        self.manifest = next
        self.storage?.active = nextSlot

        // Readers can still use the old slot until the new manifest is visible.
        if let previousSlot, previousSlot != nextSlot {
            await Self.discard(paths.packagesDirectory(for: previousSlot))
        }
    }

    private func saveTemporary(
        _ next: Manifest,
        replacingFiles resolution: Preparation.Resolution?,
        configuration: Configuration,
        interruption: Interruption,
    ) async throws {
        guard let resolution else {
            try saveManifestInMemory(next, interruption: interruption)
            return
        }

        let staged: FilePath? = if next.packages.isEmpty {
            nil
        } else {
            try await FileSystem.shared.createTemporaryDirectory(
                template: configuration.paths.temporaryDirectoryTemplate,
            )
        }

        try await Self.discardOnFailure(staged) {
            if let staged {
                try await Self.stagePackages(resolution, in: staged, interruption: interruption)
            }
            try interruption.seal()
        }

        manifest = next
        if let previous = exchange(&temporary, with: staged) {
            await Self.discard(previous)
        }
    }

    private func saveManifestInMemory(_ next: Manifest, interruption: Interruption) throws {
        try interruption.seal()
        manifest = next
    }
}

// MARK: Environment + Filesystem operations

extension Environment {
    static func identifier() -> String {
        let value = String(UInt128.random(in: .min ... .max), radix: 16)
        return String(repeating: "0", count: 32 - value.utf8.count) + value
    }

    static func publishFile(_ source: FilePath, at target: FilePath) throws {
        // Readers see either the previous file or its completed replacement.
        try unsafe source.withPlatformString { source in
            try unsafe target.withPlatformString { target in
                guard unsafe rename(source, target) == 0 else {
                    throw Errno(rawValue: errno)
                }
            }
        }
    }

    static func resolvedPath(_ path: FilePath) throws -> FilePath {
        try unsafe path.withPlatformString { path in
            guard let resolved = unsafe realpath(path, nil) else {
                throw Errno(rawValue: errno)
            }
            defer { unsafe free(resolved) }
            return unsafe FilePath(platformString: resolved)
        }
    }

    static func unlinkIfPresent(_ path: FilePath) throws {
        try unsafe path.withPlatformString { path in
            guard unsafe unlink(path) == 0 || errno == ENOENT else {
                throw Errno(rawValue: errno)
            }
        }
    }

    private static func invalid(_ message: String) -> Failure {
        Failure(.valueError, message: message)
    }
}

// MARK: Environment.Storage

private extension Environment {
    struct Storage {
        let paths: Runtime.Paths.Environment
        let lease: FileDescriptor

        var active: Slot?

        // Persist an empty manifest too when removing the last slot or local requirement.
        func needsPublication(_ next: Publication, replacing previous: Manifest?) -> Bool {
            let hasSlot = active != nil || next.active != nil
            return hasSlot || !next.manifest.local.isEmpty || previous?.local.isEmpty == false
        }

        func publication(for manifest: Manifest, replacingFiles: Bool) -> Publication {
            let slot: Slot? = if replacingFiles {
                manifest.packages.isEmpty ? nil : (active?.other ?? .a)
            } else {
                active
            }
            return Publication(active: slot, manifest: manifest)
        }
    }
}

// MARK: Environment + Persistent storage

extension Environment {
    private static func openStorage(
        at root: FilePath,
        using service: Service,
        expectedABI: [String],
    ) async throws -> (storage: Storage, manifest: Manifest?) {
        try await createStorageDirectory(at: root)

        let paths = Runtime.Paths.Environment(directory: root)
        let lease = try acquireLease(at: paths.lockFile, for: root)
        do {
            let claimed = try isClaimed(lease)
            let publication = try await readPublication(
                in: paths,
                using: service,
                expectedABI: expectedABI,
            )

            let storage = Storage(paths: paths, lease: lease, active: publication?.active)
            try await prepareSlots(in: storage, claimed: claimed)

            if !claimed {
                // Claim the root only after confirming the reserved paths are available.
                _ = try lease.writeAll(toAbsoluteOffset: 0, [leaseMarker])
            }

            return (storage, publication?.manifest)
        } catch {
            releaseLease(lease)
            throw error
        }
    }

    private static func prepareSlots(in storage: Storage, claimed: Bool) async throws {
        let files = FileSystem.shared
        let inactivePackages = Slot.allCases
            .filter { $0 != storage.active }
            .map { storage.paths.packagesDirectory(for: $0) }

        // The lease marker allows cleanup of files left by a previous writer.
        for path in inactivePackages + [storage.paths.stagedManifestFile] {
            if claimed {
                _ = try? await files.removeItem(at: path)
            } else if try await files.info(forFileAt: path, infoAboutSymbolicLink: true) != nil {
                throw invalid("Reserved package environment path is occupied: \(path)")
            }
        }
    }

    static func createStorageDirectory(at root: FilePath) async throws {
        do {
            try await FileSystem.shared.createDirectory(at: root, withIntermediateDirectories: true)
        } catch var error as FileSystemError where error.code == .fileAlreadyExists {
            error.code = .invalidArgument
            throw error
        }
    }
}

// MARK: Environment + Manifest I/O

extension Environment {
    static func publishManifest(
        _ manifest: some Encodable & Sendable,
        stagingAt staged: FilePath,
        to target: FilePath,
        using service: Service,
        interruption: Interruption,
    ) async throws {
        try await writeManifest(manifest, to: staged, using: service)

        // Finish interruption checks before the rename makes the new state visible.
        try interruption.seal()
        try publishFile(staged, at: target)
    }

    private static func writeManifest(
        _ manifest: some Encodable & Sendable,
        to path: FilePath,
        using service: Service,
    ) async throws {
        let json = try await service.encodeManifest(manifest)
        try await FileSystem.shared.withFileHandle(
            forWritingAt: path,
            options: .newFile(replaceExisting: false, permissions: .ownerReadWrite),
        ) { handle in
            try await handle.write(contentsOf: json.utf8, toAbsoluteOffset: 0)
            try await handle.synchronize()
        }
    }

    private static func readPublication(
        in paths: Runtime.Paths.Environment,
        using service: Service,
        expectedABI: [String],
    ) async throws -> Publication? {
        let publication = try await readManifest(
            at: paths.manifestFile,
            using: service,
            as: Publication.self,
        )
        guard let publication else {
            return nil
        }

        try await validatePublication(publication, in: paths, expectedABI: expectedABI)
        return publication
    }

    static func readManifest<Value: Decodable & Sendable>(
        at path: FilePath,
        using service: Service,
        as type: Value.Type,
    ) async throws -> Value? {
        let info = try await FileSystem.shared.info(forFileAt: path, infoAboutSymbolicLink: true)
        guard let info else {
            return nil
        }
        guard info.type == .regular else {
            throw invalid("Expected a regular package environment manifest: \(path)")
        }

        let bytes = try await [UInt8](contentsOf: path, maximumSizeAllowed: .unlimited)
        return try await service.decodeManifest(bytes, as: type)
    }

    private static func validatePublication(
        _ publication: Publication,
        in paths: Runtime.Paths.Environment,
        expectedABI: [String],
    ) async throws {
        guard publication.manifest.abi == expectedABI else {
            throw invalid("The environment was prepared for a different Python runtime")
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
            throw invalid("The active package directory is missing or invalid")
        }
    }
}

// MARK: Environment + Staging cleanup

extension Environment {
    static func discard(_ path: FilePath) async {
        await startDiscarding(path).value
    }

    private static func startDiscarding(_ path: FilePath) -> Task<Void, Never> {
        // Cleanup can outlive a cancelled operation or the environment's deinit.
        Task { _ = try? await FileSystem.shared.removeItem(at: path) }
    }

    static func discardOnFailure(
        _ staged: FilePath?,
        _ operation: () async throws -> Void,
    ) async throws {
        do {
            try await operation()
        } catch {
            if let staged {
                await discard(staged)
            }
            throw error
        }
    }
}

// MARK: Environment + Exclusive lease

private extension Environment {
    static let leaseMarker: UInt8 = 1

    static func isClaimed(_ lease: FileDescriptor) throws -> Bool {
        var bytes = [UInt8](repeating: 0, count: 2)
        let count = try bytes.withUnsafeMutableBytes { buffer in
            try unsafe lease.read(fromAbsoluteOffset: 0, into: buffer)
        }

        if count == 0 {
            return false
        }
        guard count == 1, bytes[0] == leaseMarker else {
            throw Self.invalid("Unrecognized package environment lock")
        }
        return true
    }

    static func acquireLease(at lock: FilePath, for root: FilePath) throws -> FileDescriptor {
        let descriptor = try FileDescriptor.open(
            lock,
            .readWrite,
            options: [.create, .closeOnExec, .noFollow],
            permissions: .ownerReadWrite,
        )

        guard flock(descriptor.rawValue, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            try? descriptor.close()
            if code == EWOULDBLOCK || code == EAGAIN {
                throw Failure(
                    .runtimeError,
                    message: "The package environment is already in use: \(root)",
                )
            }
            throw Errno(rawValue: code)
        }
        return descriptor
    }

    static func releaseLease(_ lease: FileDescriptor?) {
        guard let lease else {
            return
        }

        // A concurrent process launch can briefly hold a duplicate until exec.
        // End the lease now, even if this isn't the last descriptor to close.
        while flock(lease.rawValue, LOCK_UN) != 0, errno == EINTR {}
        try? lease.close()
    }
}

// MARK: Environment + Cache cleanup

extension Environment {
    static func clearCache(at root: FilePath) async throws {
        let paths = Runtime.Paths(cacheDirectory: root)
        try await clearCacheArtifacts(in: paths.wheelsDirectory, removesPartialInstalls: false)
        try await clearCacheArtifacts(in: paths.environmentsDirectory, removesPartialInstalls: true)
        try await clearCacheArtifacts(in: root.appending("bundles"), removesPartialInstalls: false)
    }

    private static func clearCacheArtifacts(
        in directory: FilePath,
        removesPartialInstalls: Bool,
    ) async throws {
        let files = FileSystem.shared
        let info = try await files.info(forFileAt: directory, infoAboutSymbolicLink: true)
        guard info?.type == .directory else {
            return
        }

        try await files.withDirectoryHandle(atPath: directory) { handle in
            for try await entry in handle.listContents() where entry.type == .directory {
                let artifact = entry.name.string
                let partial = removesPartialInstalls && isPartialInstallation(artifact)
                if isLowercaseHex(artifact, length: 64) || partial {
                    try await files.removeItem(at: entry.path)
                }
            }
        }
    }

    private static func isPartialInstallation(_ name: String) -> Bool {
        let prefix = Runtime.Paths.installationPrefix
        return name.hasPrefix(prefix) && isLowercaseHex(name.dropFirst(prefix.count), length: 32)
    }

    private static func isLowercaseHex(_ name: some StringProtocol, length: Int) -> Bool {
        name.utf8.count == length && name.utf8.allSatisfy { byte in
            (0x30 ... 0x39).contains(byte) || (0x61 ... 0x66).contains(byte)
        }
    }
}

// MARK: Environment + Wheel installation

extension Environment {
    @discardableResult
    static func stagePackages(
        _ resolution: Preparation.Resolution,
        in root: FilePath,
        interruption: Interruption,
    ) async throws -> FilePath {
        let directory = Runtime.Paths.Environment(directory: root).temporaryPackagesDirectory
        try await stageFiles(resolution, into: directory, interruption: interruption)
        return directory
    }

    private static func stageFiles(
        _ resolution: Preparation.Resolution,
        into directory: FilePath,
        interruption: Interruption,
    ) async throws {
        let files = FileSystem.shared
        try await files.createDirectory(at: directory, withIntermediateDirectories: true)
        var created = Set([directory])

        func stageMember(_ relative: FilePath, from origin: FilePath) async throws {
            try interruption.check()

            let source = origin.pushing(relative)
            let target = directory.pushing(relative)
            let parent = target.removingLastComponent()
            if created.insert(parent).inserted {
                try await files.createDirectory(at: parent, withIntermediateDirectories: true)
            }

            try await linkOrCopyMember(source, to: target, relative: relative)
        }

        // Stable order makes the first reported collision reproducible.
        let distributions = resolution.distributions.sorted { left, right in left.key < right.key }
        for (_, distribution) in distributions {
            let origin = distribution.directory.file
            for member in distribution.files {
                try await stageMember(member.path, from: origin)
            }
        }
    }

    private static func linkOrCopyMember(
        _ source: FilePath,
        to target: FilePath,
        relative: FilePath,
    ) async throws {
        guard let error = hardLink(source, to: target) else {
            return
        }

        func collision() -> Failure {
            invalid("Package file collision: \(relative)")
        }

        switch error {
        case .fileExists:
            throw collision()
        case .improperLink:
            // Hard links cannot cross volumes. Copy the file under the same collision policy.
            do {
                try await FileSystem.shared.copyItem(at: source, to: target)
            } catch let error as FileSystemError where error.code == .fileAlreadyExists {
                throw collision()
            }
        default:
            throw error
        }
    }

    private static func hardLink(_ source: FilePath, to target: FilePath) -> Errno? {
        unsafe source.withPlatformString { source in
            unsafe target.withPlatformString { target in
                unsafe link(source, target) == 0 ? nil : Errno(rawValue: errno)
            }
        }
    }
}
