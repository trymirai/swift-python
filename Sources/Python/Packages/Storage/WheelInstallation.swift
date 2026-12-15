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

// MARK: - WheelInstallation

enum WheelInstallation {
    @discardableResult
    static func stagePackages(
        _ resolution: Environment.Preparation.Resolution,
        in root: FilePath,
        interruption: Interruption,
    ) async throws -> FilePath {
        let directory = Runtime.Paths.Environment(directory: root).temporaryPackagesDirectory
        try await stageFiles(resolution, into: directory, interruption: interruption)
        return directory
    }

    static func stageFiles(
        _ resolution: Environment.Preparation.Resolution,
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
            Failure(.valueError, message: "Package file collision: \(relative)")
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
