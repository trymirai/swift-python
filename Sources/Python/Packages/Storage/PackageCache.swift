//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import SystemPackage

enum PackageCache {
    static func clear(at root: FilePath) async throws {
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
