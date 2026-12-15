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

// MARK: - Environment.Persistent

extension Environment {
    struct Persistent: Sendable {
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

extension Environment.Persistent {
    static func open(
        at root: FilePath,
        using service: PackageService,
        expectedABI: [String],
    ) async throws -> (storage: Environment.Persistent, manifest: Environment.Manifest?) {
        try await Staging.createDirectory(at: root)

        let paths = Runtime.Paths.Environment(directory: root)
        let lease = try acquireLease(at: paths.lockFile, for: root)
        do {
            let claimed = try isClaimed(lease)
            let publication = try await Environment.Publication.read(
                in: paths,
                using: service,
                expectedABI: expectedABI,
            )

            let storage = Environment.Persistent(
                paths: paths,
                lease: lease,
                active: publication?.active,
            )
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

    private static func prepareSlots(
        in storage: Environment.Persistent,
        claimed: Bool,
    ) async throws {
        let files = FileSystem.shared
        let inactivePackages = Environment.Slot.allCases
            .filter { $0 != storage.active }
            .map { storage.paths.packagesDirectory(for: $0) }

        // The lease marker allows cleanup of files left by a previous writer.
        for path in inactivePackages + [storage.paths.stagedManifestFile] {
            if claimed {
                _ = try? await files.removeItem(at: path)
            } else if try await files.info(forFileAt: path, infoAboutSymbolicLink: true) != nil {
                throw Failure(
                    .valueError,
                    message: "Reserved package environment path is occupied: \(path)",
                )
            }
        }
    }

    private static let leaseMarker: UInt8 = 1

    private static func isClaimed(_ lease: FileDescriptor) throws -> Bool {
        var bytes = [UInt8](repeating: 0, count: 2)
        let count = try bytes.withUnsafeMutableBytes { buffer in
            try unsafe lease.read(fromAbsoluteOffset: 0, into: buffer)
        }

        if count == 0 {
            return false
        }
        guard count == 1, bytes[0] == leaseMarker else {
            throw Failure(.valueError, message: "Unrecognized package environment lock")
        }
        return true
    }

    private static func acquireLease(
        at lock: FilePath,
        for root: FilePath,
    ) throws -> FileDescriptor {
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
