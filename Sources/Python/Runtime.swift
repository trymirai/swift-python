//
//  Created by Anton Spivak
//

// MARK: - Runtime

/// Creates Python sessions and manages shared package resources.
///
/// Sessions and scripts run with the calling process's file permissions.
/// The host is responsible for running untrusted code in a restricted process.
public struct Runtime: Sendable {
    let packaging: Environment.Service.Lazy

    /// Shares the wheel cache and application packages across sessions. Explicit package
    /// sources and custom indexes are validated here. The default installer opens on demand.
    public init(
        packages: [PackageSource] = [],
        cacheDirectory: String? = nil,
        packageIndex: String = "https://pypi.org/simple/",
    ) async throws {
        let packages = try packages.map { try $0.resolved() }
        let cache = try cacheDirectory.map(Path.init)
        let packaging = Environment.Service.Lazy(
            packages: packages,
            options: .init(
                cacheDirectory: cache,
                packageIndex: packageIndex,
            ),
        )

        if !packages.isEmpty || packageIndex != "https://pypi.org/simple/" {
            _ = try await packaging.open()
        }

        self.packaging = packaging
    }

    /// Creates a runtime using the host's explicit package-cache paths.
    public init(
        packages: [PackageSource] = [],
        paths: Paths,
        packageIndex: String = "https://pypi.org/simple/",
    ) async throws {
        try await self.init(
            packages: packages,
            cacheDirectory: paths.cacheDirectory.string,
            packageIndex: packageIndex,
        )
    }
}
