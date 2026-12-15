//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

enum ManifestFile {
    static func publishManifest(
        _ manifest: some Encodable & Sendable,
        stagingAt staged: FilePath,
        to target: FilePath,
        using service: PackageService,
        interruption: Interruption,
    ) async throws {
        try await writeManifest(manifest, to: staged, using: service)

        // Finish interruption checks before the rename makes the new state visible.
        try interruption.seal()
        try Staging.publishFile(staged, at: target)
    }

    private static func writeManifest(
        _ manifest: some Encodable & Sendable,
        to path: FilePath,
        using service: PackageService,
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

    static func readManifest<Value: Decodable & Sendable>(
        at path: FilePath,
        using service: PackageService,
        as type: Value.Type,
    ) async throws -> Value? {
        let info = try await FileSystem.shared.info(forFileAt: path, infoAboutSymbolicLink: true)
        guard let info else {
            return nil
        }
        guard info.type == .regular else {
            throw Failure(
                .valueError,
                message: "Expected a regular package environment manifest: \(path)",
            )
        }

        let bytes = try await [UInt8](contentsOf: path, maximumSizeAllowed: .unlimited)
        return try await service.decodeManifest(bytes, as: type)
    }
}
