//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - PackageService.Lazy

extension PackageService {
    final class Lazy: Sendable {
        let packages: [Runtime.PackageSource.Resolved]
        let options: Options

        private let instance: Mutex<PackageService?> = .init(nil)

        init(packages: [Runtime.PackageSource.Resolved], options: Options) {
            self.packages = packages
            self.options = options
        }

        func open() async throws -> (PackageService, Environment.Configuration) {
            try Task.checkCancellation()
            let service = try sharedService()
            let configuration = try await service.open(packages: packages, options: options)
            return (service, configuration)
        }

        func open(
            project: Runtime.Path?,
            packages: [Runtime.PackageSource.Resolved],
        ) async throws -> (
            service: PackageService,
            configuration: Environment.Configuration,
            sources: [Runtime.PackageSource.Resolved],
        ) {
            let (service, application) = try await open()
            let sources = try await projectSources(packages, at: project, using: service)
            guard !sources.isEmpty else {
                return (service, application, [])
            }

            let configuration = try await service.configuration(for: sources + self.packages)
            return (service, configuration, sources)
        }

        // Explicit session sources take precedence over discovery in the project.
        private func projectSources(
            _ packages: [Runtime.PackageSource.Resolved],
            at project: Runtime.Path?,
            using service: PackageService,
        ) async throws -> [Runtime.PackageSource.Resolved] {
            guard
                packages.isEmpty,
                let project,
                let source = try await service.projectPackageSource(at: project)
            else {
                return packages
            }
            return [source]
        }

        private func sharedService() throws -> PackageService {
            try instance.withLock { instance in
                if let instance {
                    return instance
                }

                let service = try PackageService()
                instance = service
                return service
            }
        }
    }
}
