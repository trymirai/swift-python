//
//  Created by Anton Spivak
//

// MARK: - Environment.Change

extension Environment {
    enum Change: Sendable {
        case resolve
        case update
        case install([String])
        case uninstall([String])

        var updatesInstalledVersions: Bool {
            if case .update = self {
                true
            } else {
                false
            }
        }
    }
}

extension Environment {
    func prepare(_ resources: Runtime.ProjectResources?) async throws {
        guard needsPreparation else {
            return
        }

        do {
            try await Interruption().run { interruption in
                _ = try await apply(
                    .resolve,
                    canReplacePackages: true,
                    interruption: interruption,
                    prepared: resources,
                )
            }
        } catch {
            // A failed preparation has no session to release the lease or temporary directory.
            await close()
            throw error
        }
    }

    func apply(
        _ change: Change,
        canReplacePackages: Bool,
        interruption: Interruption,
        prepared: Runtime.ProjectResources? = nil,
    ) async throws -> Session.Packages.Change {
        if case .resolve = change, !needsPreparation, manifest == nil {
            return .applied
        }

        let (service, configuration) = try await open()
        let previous = manifest ?? Manifest(abi: configuration.abi)

        let requirements = try await resolutionRequirements(
            prepared: prepared,
            abi: configuration.abi,
            using: service,
            interruption: interruption,
        )
        let local = try await localRequirements(
            after: change,
            manifest: previous,
            configuration: configuration,
            using: service,
            interruption: interruption,
        )

        func resolvePackages() async throws -> Preparation {
            let request = PackageService.Request.prepare(
                requirements: requirements,
                base: configuration.base,
                local: local.ordered,
                removed: local.removed,

                installed: previous.packages,
                fingerprint: previous.fingerprint,
                update: change.updatesInstalledVersions,
                replaceFiles: canReplacePackages,
            )

            let result = try await service.request(request, interruption: interruption)
            try interruption.check()
            return result
        }

        let resolution: Preparation.Resolution?
        switch try await resolvePackages() {
        case .unchanged:
            // The wheel set can stay unchanged when local requirements change.
            resolution = nil
        case let .resolved(packages):
            resolution = packages
        case .requiresReset:
            return .requiresReset
        }

        let next = previous.updating(local: local.byName, resolution: resolution)
        try await storage.save(
            next,
            replacing: previous,
            resolution: resolution,
            using: service,
            configuration: configuration,
            interruption: interruption,
        )
        return .applied
    }

    private func resolutionRequirements(
        prepared: Runtime.ProjectResources?,
        abi: [String],
        using service: PackageService,
        interruption: Interruption,
    ) async throws -> [String] {
        if let prepared {
            guard prepared.abi == abi else {
                throw Failure("Prepared dependencies target a different Python ABI.")
            }
            return prepared.requirements
        }

        guard let projectDirectory else {
            return requirements
        }

        let project = try await service.projectRequirements(
            at: projectDirectory,
            interruption: interruption,
        )
        return project + requirements
    }

    private func localRequirements(
        after change: Change,
        manifest: Manifest,
        configuration: Configuration,
        using service: PackageService,
        interruption: Interruption,
    ) async throws -> (byName: [String: String], ordered: [String], removed: [String]) {
        var byName = manifest.local
        var order = byName.keys.sorted()
        var removed = [String]()

        switch change {
        case let .install(requirements):
            let additions = try await service.request(
                .normalize(requirements),
                interruption: interruption,
            )

            for requirement in additions {
                if byName.updateValue(requirement.declaration, forKey: requirement.name) == nil {
                    order.append(requirement.name)
                }
            }

        case let .uninstall(packages):
            removed = try await service.request(
                .names(packages),
                interruption: interruption,
            )
            byName = try manifest.removingLocalRequirements(removed, base: configuration.base)

        case .resolve, .update:
            break
        }

        // Preserve the order of newly requested packages after the saved names.
        return (byName, order.compactMap { byName[$0] }, removed)
    }
}

private extension Environment.Manifest {
    func removingLocalRequirements(
        _ names: [String],
        base: [String: Environment.BasePackage],
    ) throws -> [String: String] {
        var remaining = local
        for name in names {
            let supplied = base[name] != nil
            let overridesBase = supplied && packages[name] != nil
            guard remaining.removeValue(forKey: name) != nil || overridesBase else {
                throw Self.removalFailure(for: name, supplied: supplied)
            }
        }
        return remaining
    }

    private static func removalFailure(for name: String, supplied: Bool) -> Failure {
        let message = if supplied {
            "Package '\(name)' belongs to a supplied source and cannot be uninstalled locally"
        } else {
            "Package '\(name)' is required by the project or another package"
        }
        return Failure(.valueError, message: message)
    }
}
