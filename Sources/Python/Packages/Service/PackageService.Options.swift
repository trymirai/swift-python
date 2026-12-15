//
//  Created by Anton Spivak
//

// MARK: - PackageService.Options

extension PackageService {
    struct Options: Sendable {
        let cacheDirectory: Runtime.Path?
        let packageIndex: String

        func resolved(in attachment: borrowing Interpreter.Attachment) throws -> ResolvedOptions {
            let paths = if let cacheDirectory {
                Runtime.Paths(cacheDirectory: cacheDirectory.file)
            } else {
                try Runtime.Paths.defaultPaths(in: attachment)
            }
            _ = try Runtime.Path(paths.cacheDirectory)

            return ResolvedOptions(paths: paths, packageIndex: packageIndex)
        }
    }
}

// MARK: - PackageService.ResolvedOptions

extension PackageService {
    struct ResolvedOptions {
        let paths: Runtime.Paths
        let packageIndex: String
    }
}

// MARK: - PackageService.ResolvedOptions + Encodable

extension PackageService.ResolvedOptions: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(paths.cacheDirectory.string, forKey: "cache")
        try encoder.encode(paths.wheelsDirectory.string, forKey: "wheels")

        try encoder.encode(Runtime.Paths.sitePackagesName, forKey: "site_packages")
        try encoder.encode(Runtime.Paths.installationPrefix, forKey: "installation_prefix")
        try encoder.encode(Runtime.Paths.downloadSuffix, forKey: "download_suffix")

        try encoder.encode(packageIndex, forKey: "index")
    }
}
