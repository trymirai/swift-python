//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

// MARK: - PackageBundle

struct PackageBundle: Sendable {
    let service: PackageService

    func write(
        project: Runtime.Path,
        module: String?,
        output: Runtime.Path,
        targetEnvironment: [String: String],
        configuration: Environment.Configuration,
        interruption: Interruption,
    ) async throws {
        let resolution = try await resolveBundleDependencies(
            for: project,
            targetEnvironment: targetEnvironment,
            configuration: configuration,
            interruption: interruption,
        )

        let destination = output.file
        let archive = Runtime.Paths.bundleStagingFile(
            for: destination,
            identifier: Staging.identifier(),
        )
        defer { try? Staging.unlinkIfPresent(archive) }

        try await FileSystem.shared.withTemporaryDirectory(
            prefix: configuration.paths.temporaryDirectory,
        ) { _, directory in
            let sitePackages = try await WheelInstallation.stagePackages(
                resolution,
                in: directory,
                interruption: interruption,
            )

            if let module {
                try await includeModule(
                    module,
                    project: project.file,
                    destination: sitePackages,
                    interruption: interruption,
                )
            }

            try await archivePackages(
                at: sitePackages,
                to: archive,
                interruption: interruption,
            )
        }

        try await Self.publishBundle(archive, at: destination, interruption: interruption)
    }

    private func resolveBundleDependencies(
        for project: Runtime.Path,
        targetEnvironment: [String: String],
        configuration: Environment.Configuration,
        interruption: Interruption,
    ) async throws -> Environment.Preparation.Resolution {
        let requirements = try await service.projectRequirements(
            at: project,
            target: targetEnvironment,
            interruption: interruption,
        )

        let preparation = try await service.request(
            .prepare(
                requirements: requirements,
                base: configuration.base,
                target: targetEnvironment,
                installed: [:],
                fingerprint: nil,
                update: false,
            ),
            interruption: interruption,
        )
        guard case let .resolved(resolution) = preparation else {
            throw Failure("Expected package files for a new bundle.")
        }

        return resolution
    }

    private func archivePackages(
        at directory: FilePath,
        to archive: FilePath,
        interruption: Interruption,
    ) async throws {
        try await FileSystem.shared.createDirectory(
            at: archive.removingLastComponent(),
            withIntermediateDirectories: true,
        )
        _ = try await service.request(
            .archive(directory: directory.string, output: archive.string),
            interruption: interruption,
        )
    }

    private static func publishBundle(
        _ archive: FilePath,
        at destination: FilePath,
        interruption: Interruption,
    ) async throws {
        let matchesExisting: Bool
        do {
            matchesExisting = try await archiveMatches(archive, at: destination)
        } catch is FileSystemError {
            // Comparison only avoids rewriting identical output. Publication reports I/O errors.
            matchesExisting = false
        }

        try interruption.seal()
        if !matchesExisting {
            try Staging.publishFile(archive, at: destination)
        }
    }

    private static func archiveMatches(
        _ archive: FilePath,
        at destination: FilePath,
    ) async throws -> Bool {
        let files = FileSystem.shared
        let existing = try await files.info(forFileAt: destination, infoAboutSymbolicLink: true)
        guard
            let existing,
            existing.type == .regular,
            try await files.info(forFileAt: archive)?.size == existing.size
        else {
            return false
        }

        return try await files.withFileHandle(forReadingAt: archive) { source in
            try await files.withFileHandle(forReadingAt: destination) { target in
                try await Self.contentsMatch(source, target, size: existing.size)
            }
        }
    }

    private static func contentsMatch(
        _ source: ReadFileHandle,
        _ target: ReadFileHandle,
        size: Int64,
    ) async throws -> Bool {
        var offset: Int64 = 0
        while offset < size {
            let length = ByteCount.bytes(min(64 * 1024, size - offset))
            let bytes = try await source.readChunk(fromAbsoluteOffset: offset, length: length)
            let count = bytes.readableBytes
            guard count > 0 else {
                return false
            }

            let existing = try await target.readChunk(fromAbsoluteOffset: offset, length: length)
            guard bytes == existing else {
                return false
            }

            offset += Int64(count)
        }
        return true
    }
}

// MARK: PackageBundle + Project module files

private extension PackageBundle {
    func includeModule(
        _ module: String,
        project: FilePath,
        destination: FilePath,
        interruption: Interruption,
    ) async throws {
        let name = try await service.request(.moduleName(module), interruption: interruption)
        let files = FileSystem.shared

        let package = project.appending(name)
        if try await files.info(forFileAt: package)?.type == .directory {
            try await Self.copyDirectory(
                package,
                to: destination.appending(name),
                interruption: interruption,
            )
            return
        }

        let filename = name + ".py"
        let source = project.appending(filename)
        guard try await files.info(forFileAt: source) != nil else {
            throw Failure(.moduleNotFoundError, message: name)
        }
        try await Self.copyProjectFile(source, to: destination.appending(filename))
    }

    private static func copyDirectory(
        _ source: FilePath,
        to destination: FilePath,
        interruption: Interruption,
    ) async throws {
        for entry in try await projectEntries(in: source) {
            try interruption.check()
            try await copyProjectEntry(entry, to: destination, interruption: interruption)
        }
    }

    private static func copyProjectEntry(
        _ entry: DirectoryEntry,
        to destination: FilePath,
        interruption: Interruption,
    ) async throws {
        let files = FileSystem.shared
        let source = entry.path
        guard let info = try await files.info(forFileAt: source) else {
            throw Failure(.fileNotFoundError, message: source.string)
        }

        let name = entry.name.string
        let target = destination.appending(entry.name)

        if info.type == .directory {
            // A directory link can escape the project tree or form a cycle.
            let link = try await files.info(forFileAt: source, infoAboutSymbolicLink: true)
            guard link?.type != .symlink else {
                return
            }
            try await copyDirectory(source, to: target, interruption: interruption)
        } else if !name.hasSuffix(".pyc") && !name.hasSuffix(".pyo") {
            try await copyProjectFile(source, to: target)
        }
    }

    private static func projectEntries(in directory: FilePath) async throws -> [DirectoryEntry] {
        try await FileSystem.shared.withDirectoryHandle(atPath: directory) { handle in
            var entries = [DirectoryEntry]()
            for try await entry in handle.listContents() {
                let name = entry.name.string
                if !name.hasPrefix("."), name != "__pycache__" {
                    entries.append(entry)
                }
            }
            entries.sort { left, right in left.name.string < right.name.string }
            return entries
        }
    }

    private static func copyProjectFile(_ source: FilePath, to target: FilePath) async throws {
        let files = FileSystem.shared
        try await files.createDirectory(
            at: target.removingLastComponent(),
            withIntermediateDirectories: true,
        )
        do {
            try await files.copyItem(at: Staging.resolvedPath(source), to: target)
        } catch let error as FileSystemError where error.code == .fileAlreadyExists {
            throw Failure(
                .valueError,
                message: "Project module collides with a dependency: \(target)",
            )
        }
    }
}
