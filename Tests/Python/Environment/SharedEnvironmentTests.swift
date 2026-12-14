//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import SystemPackage
import Testing

@Test(.timeLimit(.minutes(1)))
func sharedPreparationKeepsSourcesAndSessionStateIndependent() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        let cache = try await fixture.runtime.paths
        let packages = try environmentPackagesDirectory(in: resources)

        #expect(resources.paths.directory == fixture.preparations.appending(resources.fingerprint))
        try await expectFileType(.regular, at: resources.paths.manifestFile)
        try await expectFileType(nil, at: resources.paths.lockFile)
        #expect(packages.starts(with: cache.environmentsDirectory))

        let first = try await fixture.runtime.session(
            resources,
            module: ProjectFixture.projectModule,
        )
        defer { await first.close() }

        let second = try await fixture.runtime.session(resources)
        defer { await second.close() }

        #expect(await first.paths == nil)
        #expect(await second.paths == nil)

        try await expectStdout("42\n", from: "counter += 1; print(answer())", in: first)
        try await expectAnswer(41, in: second)

        await first.close()

        try await expectAnswer(41, in: second)
        try await expectFileType(.directory, at: packages)
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func concurrentSharedPreparationsPublishCompleteSources(_ separateRuntimes: Bool) async throws {
    try await ProjectFixture.withFixture { fixture in
        let other = separateRuntimes ? try await fixture.rebuildRuntime() : fixture.runtime
        let results = try await fixture.prepareConcurrently(with: other)

        #expect(Set(results.map(\.fingerprint)).count == 1)
        #expect(Set(results.map(\.paths)).count == 1)

        for resources in results {
            try await expectAnswer(41, from: resources, using: fixture.runtime)
        }
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func sharedPreparationReopensOfflineAndRepairsEnvironment(
    removeUnpackedWheel: Bool,
) async throws {
    try await ProjectFixture.withFixture { fixture in
        let first = try await fixture.prepareResources()
        let initial = try await FileSystem.shared.info(forFileAt: first.paths.manifestFile)

        try await fixture.takeIndexOffline()
        let runtime = try await fixture.rebuildRuntime()
        let cached = try await fixture.prepareResources(using: runtime)
        let repeated = try await FileSystem.shared.info(forFileAt: cached.paths.manifestFile)

        #expect(first.fingerprint == cached.fingerprint)
        #expect(initial?.lastDataModificationTime == repeated?.lastDataModificationTime)

        let packages = try environmentPackagesDirectory(in: cached)
        try await FileSystem.shared.removeItem(at: packages.removingLastComponent())
        if removeUnpackedWheel {
            try await removeFirstUnpackedWheel(in: runtime.paths)
        }

        let repaired = try await fixture.prepareResources(using: runtime)
        try await expectAnswer(41, from: repaired, using: runtime)
    }
}

private func removeFirstUnpackedWheel(in paths: Python::Runtime.Paths) async throws {
    let digests = try await ProjectFixture.directoryNames(at: paths.wheelsDirectory)
    let digest = try #require(digests.first)
    let packages = paths.wheelPackagesDirectory(digest: digest.string)
    try await FileSystem.shared.removeItem(at: packages)
}

// MARK: - Dependencies and source precedence

@Test(.timeLimit(.minutes(1)))
func sharedDependencyUpdatesKeepOlderSourcesUsable() async throws {
    try await ProjectFixture.withFixture { fixture in
        let old = try await fixture.prepareResources()
        let first = try await fixture.runtime.session(old)
        defer { await first.close() }
        _ = try await first.evaluate("pass")

        try await fixture.addDependencyUpdate()
        let kept = try await fixture.prepareResources()
        #expect(kept.fingerprint == old.fingerprint)

        let updated = try await fixture.prepareResources(update: true)
        try await withSession(fixture.runtime.session(updated)) { session in
            try await expectAnswer(42, in: session)
            try await first.reset()
            try await expectAnswer(41, in: first)
        }

        try await fixture.writeRequirements("sampleextra==1\n")
        let changed = try await fixture.prepareResources()
        #expect(changed.fingerprint != old.fingerprint)

        try await withSession(fixture.runtime.session(packages: changed.sources)) { session in
            try await expectStdout(
                "9\n",
                from: "import sampleextra; print(sampleextra.VALUE)",
                in: session,
            )
        }
    }
}

@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func sharedPreparationKeepsProjectSourcePrecedence(_ explicit: Bool) async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.prepareProjectVirtualEnvironment()
        let sources: [Python::Runtime.PackageSource] = if explicit {
            [try await fixture.preparePackageSource("explicit", version: "4.0", value: 47)]
        } else {
            []
        }
        let resources = try await fixture.prepareResources(packages: sources)

        try await withSession(fixture.runtime.session(resources)) { session in
            try await expectStdout(
                explicit ? "47\n" : "27\n",
                from: "import sharedbase; print(sharedbase.VALUE)",
                in: session,
            )
        }
    }
}

@Test(.timeLimit(.minutes(1)))
func sharedPreparationMergesWheelsExtendingOnePythonPackage() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.writeRequirements("sampledep>=1\nsampleplugin==1\n")
        let resources = try await fixture.prepareResources()

        try await withSession(fixture.runtime.session(resources)) { session in
            try await expectStdout(
                "10\n",
                from: "import sampledep.plugin; print(sampledep.plugin.VALUE)",
                in: session,
            )
        }
    }
}

@Test
func preparedSessionsReuseRequirementsUntilExplicitResolution() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        try await fixture.writeRequirements("???")

        try await withSession(fixture.runtime.session(resources)) { session in
            try await expectAnswer(41, in: session)

            try await session.reset()
            await #expect(throws: (any Error).self) {
                try await session.packages.resolve()
            }
        }
    }
}

@Test(.timeLimit(.minutes(1)))
func mutableSessionPackagesDoNotChangeSharedPreparation() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        let original = try await fixture.readManifest(at: resources.paths.manifestFile)

        let session = try await fixture.runtime.session(
            resources,
            environmentDirectory: fixture.environment,
        )
        defer { await session.close() }

        #expect(try await session.packages.install(requirements: ["sampleextra"]) == .applied)

        try await checkMutableEnvironment(of: session, in: fixture)

        try await expectStdout(
            "9\n",
            from: "import sampleextra; print(sampleextra.VALUE)",
            in: session,
        )
        try await withSession(fixture.runtime.session(resources)) { other in
            try await expectStdout(
                "None\n",
                from: "import importlib.util; print(importlib.util.find_spec('sampleextra'))",
                in: other,
            )
            #expect(try await fixture.readManifest(at: resources.paths.manifestFile) == original)
        }
    }
}

private func checkMutableEnvironment(
    of session: Python::Session,
    in fixture: ProjectFixture,
) async throws {
    let paths = try #require(await session.paths)
    #expect(paths.directory == fixture.environmentRoot)
    try await expectFileType(.regular, at: paths.manifestFile)
    try await expectFileType(.regular, at: paths.lockFile)
    try await expectFileType(.directory, at: paths.packagesDirectory(for: .a))
}

// MARK: - Failed publication

@MainActor
@Test(.timeLimit(.minutes(1)))
func cancelledSharedPreparationLeavesPublishedSourcesUnchanged() async throws {
    try await ProjectFixture.withFixture { fixture in
        let initial = try await fixture.prepareResources()
        try await fixture.expectUnchangedManifest(of: initial) {
            let task = Task { @MainActor in try await fixture.prepareResources(update: true) }
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }
}

@Test(.timeLimit(.minutes(1)))
func failedSharedUpdateKeepsPublishedSources() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        try await fixture.expectUnchangedManifest(of: resources) {
            try await fixture.takeIndexOffline()
            await #expect(throws: (any Swift::Error).self) {
                try await fixture.prepareResources(update: true)
            }
        }

        let cached = try await fixture.prepareResources()
        try await expectAnswer(41, from: cached, using: fixture.runtime)
    }
}

@Test(.timeLimit(.minutes(1)))
func sharedPackageCollisionsDoNotPublishIncompleteSources() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        try await fixture.expectUnchangedManifest(of: resources) {
            try await fixture.addConflictingDependency()
            try await fixture.writeRequirements("sampledep>=1\nsampleconflict==1\n")
            let error = try await #require(throws: (any Swift::Error).self) {
                try await fixture.prepareResources()
            }
            #expect(String(describing: error).lowercased().contains("collision"))
        }

        try await fixture.writeRequirements("sampledep>=1\n")
        let cached = try await fixture.prepareResources()
        #expect(cached.fingerprint == resources.fingerprint)
    }
}

// MARK: - Package cache

@Test(.timeLimit(.minutes(1)))
func sharedEnvironmentsReuseWheelUnpacks() async throws {
    try await ProjectFixture.withFixture { fixture in
        let original = try await fixture.prepareResources()
        let paths = try await fixture.runtime.paths
        let cachedFile = try await checkUnpackedWheels(in: paths)

        let first = try await fixture.runtime.session(original)
        defer { await first.close() }
        try await checkCachedDependency([cachedFile], in: first)

        try await fixture.writeRequirements("sampledep>=1\nsampleextra==1\n")
        let expanded = try await fixture.prepareResources()
        let originalPackages = try environmentPackagesDirectory(in: original)
        let expandedPackages = try environmentPackagesDirectory(in: expanded)
        #expect(originalPackages != expandedPackages)

        let second = try await fixture.runtime.session(expanded)
        defer { await second.close() }
        let originalFile = originalPackages.appending("sampledep/__init__.py")
        try await checkCachedDependency([cachedFile, originalFile], in: second)
    }
}

private func checkUnpackedWheels(in paths: Python::Runtime.Paths) async throws -> FilePath {
    let digests = try await ProjectFixture.directoryNames(at: paths.wheelsDirectory)
    #expect(digests.count == 2)

    var dependency: FilePath?
    for digest in digests {
        let directory = paths.wheelDirectory(digest: digest.string)
        let packages = paths.wheelPackagesDirectory(digest: digest.string)
        if let module = try await checkWheelContents(at: directory, packages: packages) {
            dependency = module
        }
    }

    for name in ["installed", "prepared"] {
        let path = paths.cacheDirectory.appending(name)
        try await expectFileType(nil, at: path)
    }
    return try #require(dependency)
}

private func checkWheelContents(
    at directory: FilePath,
    packages: FilePath,
) async throws -> FilePath? {
    let entries = try await ProjectFixture.directoryNames(at: directory)
    let archives = entries.filter { $0.string.hasSuffix(".whl") }
    let archive = try #require(archives.first)
    #expect(archives.count == 1)

    let isDependency = archive.string.hasPrefix("sampledep-")
    var expected: Set<String> = [archive.string, "site-packages"]
    if isDependency {
        expected.insert("data")
    }
    #expect(Set(entries.map(\.string)) == expected)

    try await expectFileType(.directory, at: packages)
    guard isDependency else {
        return nil
    }

    let data = try await [UInt8](
        contentsOf: directory.appending("data/share/sampledep.txt"),
        maximumSizeAllowed: .unlimited,
    )
    #expect(data == Array("embedded asset".utf8))
    return packages.appending("sampledep/__init__.py")
}

private func checkCachedDependency(
    _ paths: [FilePath],
    in session: Python::Session,
) async throws {
    try await session.set(paths.map(\.string), forKey: "cached_files")
    _ = try await session.evaluate("""
    from pathlib import Path

    dependency = Path(sampledep.__file__)
    assert not dependency.is_symlink()
    for path in cached_files:
        assert dependency.samefile(path)
    """)
}

@Test(.timeLimit(.minutes(1)))
func packageCacheClearsWheelArtifactsAndSharedEnvironments() async throws {
    try await ProjectFixture.withFixture { fixture in
        let resources = try await fixture.prepareResources()
        let paths = try await fixture.runtime.paths
        try await createPartialInstallations(in: paths)

        let caches = [paths.wheelsDirectory, paths.environmentsDirectory]
        for directory in caches {
            try await "keep".write(toFileAt: directory.appending("keep.txt"))
        }

        try await fixture.expectUnchangedManifest(of: resources) {
            try await Python::Runtime.clearPackageCache(at: paths.cacheDirectory.string)
        }

        for directory in caches {
            #expect(try await ProjectFixture.directoryNames(at: directory) == ["keep.txt"])
        }
    }
}

private func createPartialInstallations(in paths: Python::Runtime.Paths) async throws {
    let wheelStaging = paths.wheelStagingDirectory(
        digest: String(repeating: "a", count: 64),
        identifier: "abcdefgh",
    )
    let environmentStaging = paths.environmentStagingDirectory(
        identifier: String(repeating: "b", count: 32),
    )
    for directory in [wheelStaging, environmentStaging] {
        try await FileSystem.shared.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
        )
    }
}

private extension ProjectFixture {
    func expectUnchangedManifest(
        of resources: Python::Runtime.ProjectResources,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ operation: () async throws -> Void,
    ) async throws {
        let path = resources.paths.manifestFile
        let original = try await readManifest(at: path)
        try await operation()
        #expect(try await readManifest(at: path) == original, sourceLocation: sourceLocation)
    }

    func prepareConcurrently(
        with other: Python::Runtime,
    ) async throws -> [Python::Runtime.ProjectResources] {
        try await withThrowingTaskGroup(of: Python::Runtime.ProjectResources.self) { group in
            for index in 0 ..< 8 {
                let runtime = index.isMultiple(of: 2) ? self.runtime : other
                group.addTask { try await prepareResources(using: runtime) }
            }

            return try await group.reduce(into: []) { $0.append($1) }
        }
    }
}

private func environmentPackagesDirectory(
    in resources: Python::Runtime.ProjectResources,
    sourceLocation: SourceLocation = #_sourceLocation,
) throws -> FilePath {
    let directory: FilePath? = if case let .directory(path)? = resources.sources.first {
        FilePath(path)
    } else {
        nil
    }
    return try #require(directory, sourceLocation: sourceLocation)
}

private func expectAnswer(
    _ value: Int,
    from resources: Python::Runtime.ProjectResources,
    using runtime: Python::Runtime,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    try await withSession(runtime.session(resources)) { session in
        try await expectAnswer(value, in: session, sourceLocation: sourceLocation)
    }
}

private func expectAnswer(
    _ value: Int,
    in session: Python::Session,
    sourceLocation: SourceLocation = #_sourceLocation,
) async throws {
    try await expectStdout(
        "\(value)\n",
        from: "print(answer())",
        in: session,
        sourceLocation: sourceLocation,
    )
}
