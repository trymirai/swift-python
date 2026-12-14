//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import SystemPackage
import Testing

@Test
func projectStartupSelectsOnlyProjectModules() async throws {
    try await withTemporaryDirectory { root in
        let project = try await writeProjectWithoutStartupPackage(in: root)
        let runtime = try await Python::Runtime(cacheDirectory: root.appending("cache").string)

        func makeSession(_ module: String?, importPaths: [String]) async throws -> Python::Session {
            try await runtime.session(
                .project(directory: project.string, module: module),
                importPaths: importPaths,
            )
        }

        func expectStartupError(
            for module: String?,
            importPaths: [String] = [],
            containing diagnostic: String,
        ) async throws {
            let session = try await makeSession(module, importPaths: importPaths)
            defer { await session.close() }

            let error = try await #require(throws: Python::Failure.self) {
                try await session.initialize()
            }
            #expect(error.traceback?.contains(diagnostic) == true)
        }

        try await expectStartupError(
            for: nil,
            containing: "ModuleNotFoundError: No startup package",
        )

        let sources = try await writeStartupCandidates(in: project)
        let selections: [(module: String?, name: String)] = [
            (nil, "alpha"),
            ("zeta", "zeta"),
            ("zeta.entry", "zeta.entry"),
            ("a", "a"),
            ("reporting", "reporting"),
        ]
        for (module, name) in selections {
            let session = try await makeSession(module, importPaths: [sources.string])
            defer { await session.close() }
            #expect(try await session.get("__name__", as: String.self) == name)
        }

        for module in ["missing", "alpha.missing", "outside", "sys"] {
            try await expectStartupError(
                for: module,
                importPaths: [root.string],
                containing: "ModuleNotFoundError: Startup module '\(module)'",
            )
        }
    }
}

private func writeProjectWithoutStartupPackage(in root: FilePath) async throws -> FilePath {
    let project = root.appending("project")
    let files = FileSystem.shared
    try await files.createDirectory(
        at: project.appending("_without_initializer"),
        withIntermediateDirectories: true,
    )
    try await "pass".write(toFileAt: project.appending("a.py"))

    let outside = root.appending("outside.py")
    try await "raise AssertionError('loaded outside the project')".write(toFileAt: outside)
    return project
}

private func writeStartupCandidates(in project: FilePath) async throws -> FilePath {
    let files = FileSystem.shared
    for name in ["zeta", "0-invalid", "alpha"] {
        let package = project.appending(name)
        try await files.createDirectory(at: package, withIntermediateDirectories: false)
        try await "pass".write(toFileAt: package.appending("__init__.py"))
    }
    try await "pass".write(toFileAt: project.appending("zeta/entry.py"))

    let sources = project.appending("src")
    try await files.createDirectory(at: sources, withIntermediateDirectories: false)
    try await "pass".write(toFileAt: sources.appending("reporting.py"))
    return sources
}

@Test
func projectPreparesPackagesBeforeStartupAndKeepsModuleGlobals() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.write(
            """
            import sampleextra
            from .helpers import plus

            base = 23
            counter = 1

            def answer():
                return plus(base, counter) + sampleextra.VALUE

            print("project")
            """,
            to: "project/assistant/__init__.py",
        )

        try await fixture.withProject { session in
            #expect(await session.startupOutput == nil)
            #expect(try await session.packages.installed()["sampledep"] == "1.0")
            #expect(try await session.packages.install(requirements: ["sampleextra"]) == .applied)
            #expect(await session.startupOutput == nil)

            let first = try await session.evaluate("counter = 10; answer()")
            #expect(first.output.stdout == "42\n")
            #expect(await session.startupOutput?.stdout == "project\n")

            try await session.reset()
            #expect(await session.startupOutput == nil)
            let restarted = try await session.evaluate("answer()")
            #expect(restarted.output.stdout == "33\n")
            #expect(await session.startupOutput?.stdout == "project\n")
        }
    }
}

@Test
func sessionInitializesSiteForPackageDirectories() async throws {
    try await withTemporaryDirectory { root in
        let files = FileSystem.shared
        let packages = root.appending("packages")
        let dependency = packages.appending("extra")
        let unmanaged = root.appending("unmanaged")
        try await files.createDirectory(at: dependency, withIntermediateDirectories: true)
        try await files.createDirectory(at: unmanaged, withIntermediateDirectories: false)
        try await "extra\n".write(toFileAt: packages.appending("paths.pth"))
        try await "unmanaged\n".write(toFileAt: root.appending("paths.pth"))
        try await "VALUE = 42\n".write(toFileAt: dependency.appending("site_dependency.py"))
        try await "VALUE = 0\n".write(toFileAt: unmanaged.appending("unmanaged_dependency.py"))

        let runtime = try await Python::Runtime(cacheDirectory: root.appending("cache").string)
        let session = try await runtime.session(
            .source("""
            import decimal
            from importlib.util import find_spec
            from site_dependency import VALUE

            assert callable(help) and callable(quit) and callable(exit)
            assert decimal.__spec__.origin.startswith("embedded:/stdlib/")
            assert find_spec("unmanaged_dependency") is None
            """),
            packages: [.directory(packages.string)],
            importPaths: [root.string],
        )
        try await withSession(session) { session in
            #expect(try await session.get("VALUE", as: Int.self) == 42)
            try await session.reset()
            #expect(try await session.get("VALUE", as: Int.self) == 42)
        }
    }
}

// MARK: Environment ownership and publication

@Test
func projectEnvironmentRequiresAnExclusiveLease() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.withProject { _ in
            let error = try await #require(throws: Python::Failure.self) {
                try await fixture.runtime.session(environmentDirectory: fixture.environment)
            }
            #expect(error.message.contains("already in use"))

            let invalidDirectory = try await #require(throws: FileSystemError.self) {
                try await fixture.runtime.session(
                    environmentDirectory: fixture.root.appending("project/pyproject.toml").string,
                )
            }
            #expect(invalidDirectory.code == .invalidArgument)
        }
    }
}

@Test
func environmentClaimsItsSlotsBeforeReapingStaging() async throws {
    try await withTemporaryDirectory { root in
        let runtime = try await Python::Runtime(cacheDirectory: root.appending("cache").string)
        let environment = root.appending("environment")
        let slot = environment.appending("site-packages-a")
        let marker = slot.appending("keep.txt")
        let files = FileSystem.shared

        try await files.createDirectory(at: slot, withIntermediateDirectories: true)
        try await "user data".write(toFileAt: marker)

        for _ in 0 ..< 2 {
            await #expect(throws: Python::Failure.self) {
                try await runtime.session(environmentDirectory: environment.string)
            }
            #expect(try await readText(at: marker) == "user data")
        }

        try await files.removeItem(at: slot)
        let session = try await runtime.session(environmentDirectory: environment.string)
        await session.close()
        try await files.createDirectory(at: slot, withIntermediateDirectories: false)

        let reopened = try await runtime.session(environmentDirectory: environment.string)
        await reopened.close()
        #expect(try await ProjectFixture.directoryNames(at: environment) == ["environment.lock"])
    }
}

@Test
func packageChangesRequireResetAndPublishOneSlot() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.withProject { session in
            try await checkChangesBeforeReset(in: session, fixture: fixture)

            let packages = session.packages
            try await session.reset()
            #expect(try await packages.update() == .applied)
            #expect(try await packages.install(requirements: ["sampleextra"]) == .applied)
            #expect(try await packages.installed()["sampledep"] == "2.0")
            try await expectStdout("42\n", from: "answer()", in: session)
            #expect(try await packages.uninstall(["sampleextra"]) == .requiresReset)

            await #expect(throws: Python::Failure.self) {
                try await packages.install(requirements: ["sharedbase>=2"])
            }

            try await session.reset()
            #expect(try await packages.uninstall(["sampleextra"]) == .applied)
            #expect(try await packages.installed()["sampleextra"] == nil)

            let entries = try await ProjectFixture.directoryNames(at: fixture.environmentRoot)
            #expect(entries == ["environment.json", "environment.lock", "site-packages-b"])
        }
    }
}

private func checkChangesBeforeReset(
    in session: Python::Session,
    fixture: ProjectFixture,
) async throws {
    let root = fixture.environmentRoot
    let cache = try await fixture.runtime.paths
    let packages = session.packages

    let installed = try await packages.installed()
    let unpacked = try await ProjectFixture.unpackedWheels(in: cache)
    #expect(installed == ["sampledep": "1.0", "sampleleaf": "1.0", "sharedbase": "1.0"])
    try await expectStdout("42\n", from: "counter = 41; answer()", in: session)
    let previous = try await fixture.readManifest()

    #expect(try await packages.install(requirements: ["sampleextra"]) == .requiresReset)
    try await fixture.addDependencyUpdate()
    #expect(try await packages.update() == .requiresReset)

    #expect(try await ProjectFixture.unpackedWheels(in: cache) == unpacked)
    #expect(try await packages.installed() == installed)
    #expect(try await fixture.readManifest() == previous)
    try await expectFileType(nil, at: root.appending("site-packages-b"))
    try await expectStdout("42\n", from: "answer()", in: session)
}

@Test
func failedPackagePublicationKeepsThePreviousSlot() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.withProject { session in
            let root = fixture.environmentRoot
            let blockedWrite = root.appending(".environment.json.tmp")
            let files = FileSystem.shared
            let previous = try await fixture.readManifest()
            let installed = try await session.packages.installed()

            try await session.reset()
            try await files.createDirectory(at: blockedWrite, withIntermediateDirectories: false)
            await #expect(throws: FileSystemError.self) {
                try await session.packages.install(requirements: ["sampleextra"])
            }

            #expect(try await session.packages.installed() == installed)
            #expect(try await fixture.readManifest() == previous)
            try await expectFileType(nil, at: root.appending("site-packages-b"))
            try await expectStdout("41\n", from: "answer()", in: session)
        }
    }
}

@Test
func savedProjectEnvironmentReopensOffline() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.addDependencyUpdate()
        try await fixture.withProject { session in
            let installed = try await session.packages.installed()
            #expect(installed["sampledep"] == "2.0")
            try await session.reset()
            #expect(try await session.packages.install(requirements: ["sampleextra"]) == .applied)
        }

        try await fixture.writeRequirements("# Project requirements\nsampledep>=1\n")
        try await fixture.write(
            """
            [project]
            name = "test-assistant"
            version = "1.0"
            dependencies = ["sampledep>=99"]
            """,
            to: "project/pyproject.toml",
        )
        let cache = fixture.cacheDirectory
        let userFile = cache.appending("wheels/keep.txt")
        try await "keep".write(toFileAt: userFile)
        try await Python::Runtime.clearPackageCache(at: cache.string)
        let remainingWheels = try await ProjectFixture.directoryNames(at: cache.appending("wheels"))
        #expect(remainingWheels == ["keep.txt"])
        try await expectFileType(nil, at: cache.appending("installed"))
        try await fixture.takeIndexOffline()

        try await fixture.withProject { session in
            let change = try await session.packages.resolve()
            #expect(change == .applied)
            try await expectStdout("42\n", from: "answer()", in: session)
            try await expectStdout(
                "9\n",
                from: "import sampleextra; print(sampleextra.VALUE)",
                in: session,
            )
        }
    }
}

@Test
func reusedEnvironmentChecksCollisionsWithChangedBasePackages() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.withProject { _ in }
        let files = FileSystem.shared
        try await files.createDirectory(
            at: fixture.root.appending("global/overlap-1.0.dist-info"),
            withIntermediateDirectories: false,
        )
        try await fixture.write(
            "Metadata-Version: 2.4\nName: overlap\nVersion: 1.0\n",
            to: "global/overlap-1.0.dist-info/METADATA",
        )
        try await fixture.write(
            "sampledep/__init__.py,,\n",
            to: "global/overlap-1.0.dist-info/RECORD",
        )
        try await files.createDirectory(
            at: fixture.root.appending("global/sampledep"),
            withIntermediateDirectories: false,
        )
        try await fixture.write("VALUE = 0\n", to: "global/sampledep/__init__.py")

        let runtime = try await fixture.rebuildRuntime()
        let error = try await #require(throws: Python::Failure.self) {
            try await runtime.session(
                fixture.projectStartup,
                environmentDirectory: fixture.environment,
            )
        }
        #expect(error.message.contains("conflicts with the application base"))
    }
}

@Test
func movingARequirementToLocalInstallPreservesItAcrossReopen() async throws {
    try await ProjectFixture.withFixture { fixture in
        let root = fixture.environmentRoot
        try await fixture.withProject { session in
            try await fixture.write(
                """
                [project]
                name = "test-assistant"
                version = "1.0"
                dependencies = []
                """,
                to: "project/pyproject.toml",
            )
            #expect(try await session.packages.install(requirements: ["sampledep>=1"]) == .applied)
            let entries = try await ProjectFixture.directoryNames(at: root)
            #expect(entries == ["environment.json", "environment.lock", "site-packages-a"])
        }
        try await fixture.takeIndexOffline()
        try await fixture.withProject { session in
            let installed = try await session.packages.installed()
            #expect(installed["sampledep"] == "1.0")
        }
    }
}

@Test
func invalidSavedManifestKeepsCurrentSlot() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.withProject { _ in }

        let root = fixture.environmentRoot
        let manifest = fixture.manifest
        let contents = try await fixture.readManifest()
        let replace = OpenOptions.Write.newFile(replaceExisting: true)

        var invalidWheel = String(decoding: contents, as: UTF8.self)
        let digest = try #require(invalidWheel.firstRange(of: #""digest":""#))
        invalidWheel.insert(contentsOf: "../", at: digest.upperBound)
        for invalid in ["{", invalidWheel] {
            try await invalid.write(toFileAt: manifest, options: replace)
            await #expect(throws: Python::Failure.self) {
                try await fixture.withProject { _ in }
            }
            try await expectFileType(.directory, at: root.appending("site-packages-a"))
            try await expectFileType(.regular, at: manifest)
        }

        try await contents.write(toFileAt: manifest, options: replace)
        try await fixture.withProject { session in
            let output = try await session.evaluate("answer()").output
            #expect(output.stdout == "41\n")
        }
    }
}

// MARK: Package source precedence

@Test(arguments: ["1.0", "2.0"])
func firstSessionPackageSourceWins(version: String) async throws {
    try await ProjectFixture.withFixture { fixture in
        let first = try await fixture.preparePackageSource(
            "first",
            version: version,
            value: 27,
            archived: true,
        )
        let second = try await fixture.preparePackageSource("second", version: "3.0", value: 37)
        let session = try await fixture.runtime.session(packages: [first, second])
        try await withSession(session) { session in
            #expect(try await session.packages.installed() == ["sharedbase": version])
            let output = try await session.evaluate("""
            import importlib.util
            import sharedbase, unrelated
            from importlib.metadata import distributions, version

            assert sharedbase.VALUE == 27 and unrelated.VALUE == 19
            assert version("sharedbase") == "\(version)"
            assert [item.version for item in distributions(name="sharedbase")] == ["\(version)"]
            assert importlib.util.find_spec("sharedbase_old") is None
            """)
            #expect(output.end == .finished)
        }

        let other = try await fixture.runtime.session()
        try await withSession(other) { session in
            #expect(try await session.packages.installed() == ["sharedbase": "1.0"])
            let output = try await session.evaluate(
                "import sharedbase, sharedbase_old; print(sharedbase.VALUE)",
            )
            #expect(output.output.stdout == "17\n")
        }
    }
}

@Test
func projectDiscoversPreparedPackages() async throws {
    try await ProjectFixture.withFixture { fixture in
        func expectSharedPackage(
            version: String,
            value: Int,
            packages: [Python::Runtime.PackageSource] = [],
        ) async throws {
            let session = try await fixture.runtime.session(
                fixture.projectStartup,
                packages: packages,
            )
            try await withSession(session) { session in
                let installed = try await session.packages.installed()
                #expect(installed["sharedbase"] == version)
                try await expectStdout(
                    "\(value)\n",
                    from: "import sharedbase; print(sharedbase.VALUE)",
                    in: session,
                )
            }
        }

        try await fixture.prepareProjectVirtualEnvironment()
        try await expectSharedPackage(version: "2.0", value: 27)

        _ = try await fixture.preparePackageSource(
            "project/site-packages",
            version: "3.0",
            value: 37,
        )
        try await expectSharedPackage(version: "3.0", value: 37)

        let explicit = try await fixture.preparePackageSource("explicit", version: "4.0", value: 47)
        try await expectSharedPackage(version: "4.0", value: 47, packages: [explicit])
    }
}

@Test
func conflictingRequirementsDoNotFallBackToRuntimePackages() async throws {
    try await ProjectFixture.withFixture { fixture in
        let project = try await fixture.preparePackageSource(
            "project-packages",
            version: "2.0",
            value: 27,
        )
        try await fixture.writeRequirements("sharedbase<2\n")
        let error = try await fixture.requireProjectConflict(with: project)
        #expect(error.message.contains("Package dependency conflict"))
        #expect(error.message.contains("sharedbase<2"))
        #expect(error.message.contains("sharedbase==2.0"))
    }
}

@Test
func conversationInstallationOverridesAndRevealsTheProjectSource() async throws {
    try await ProjectFixture.withFixture { fixture in
        let project = try await fixture.preparePackageSource(
            "project-packages",
            version: "2.0",
            value: 27,
        )
        try await fixture.addSharedPackageWheels()

        func withLocalEnvironment(_ test: (Python::Session) async throws -> Void) async throws {
            let session = try await fixture.runtime.session(
                environmentDirectory: fixture.environment,
                packages: [project],
            )
            try await withSession(session, test)
        }

        try await withLocalEnvironment { session in
            let override = try await session.packages.install(requirements: ["sharedbase>2"])
            #expect(override == .applied)
            let retained = try await session.packages.install(requirements: ["sharedbase>=2"])
            #expect(retained == .applied)
        }

        try await fixture.writeRequirements("sharedbase<3\n")
        let conflict = try await fixture.requireProjectConflict(with: project)
        #expect(conflict.message.contains("sharedbase<3"))
        #expect(conflict.message.contains("sharedbase==3.0"))

        try await withLocalEnvironment { session in
            #expect(try await session.packages.installed() == ["sharedbase": "3.0"])
            let output = try await session.evaluate("""
            import sharedbase
            from importlib.metadata import version

            assert version("sharedbase") == "3.0"
            print(sharedbase.VALUE)
            """)
            #expect(output.output.stdout == "33\n")

            #expect(try await session.packages.uninstall(["sharedbase"]) == .requiresReset)
            try await session.reset()
            #expect(try await session.packages.uninstall(["sharedbase"]) == .applied)
            #expect(try await session.packages.installed() == ["sharedbase": "2.0"])
            let fallback = try await session.evaluate("import sharedbase; print(sharedbase.VALUE)")
            #expect(fallback.output.stdout == "27\n")
        }
    }
}

private extension ProjectFixture {
    func requireProjectConflict(
        with package: Python::Runtime.PackageSource,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) async throws -> Python::Failure {
        try await #require(throws: Python::Failure.self, sourceLocation: sourceLocation) {
            try await runtime.session(
                projectStartup,
                environmentDirectory: environment,
                packages: [package],
            )
        }
    }
}

// MARK: Project bundles

@Test(arguments: [false, true])
func projectBundleLoadsFromEmbeddedBytesAndDisk(asynchronous: Bool) async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.addDependencyUpdate()
        if asynchronous {
            try await fixture.enableAsyncProjectStartup()
        }

        let archive = try await buildProjectArchive(in: fixture)
        let bytes = try await [UInt8](contentsOf: archive, maximumSizeAllowed: .unlimited)
        let resources = fixture.root.appending("resources")
        try await FileSystem.shared.createDirectory(
            at: resources,
            withIntermediateDirectories: false,
        )

        let cache = fixture.root.appending("bundle-cache")
        let packageIndex = try await fixture.fileURL(for: "missing-index")
        let application = Python::Runtime.PackageSource.directory(
            fixture.root.appending("global").string,
        )
        let sources: [Python::Runtime.PackageSource] = [.embedded(bytes), .archive(archive.string)]

        for source in sources {
            let runtime = try await Python::Runtime(
                packages: [application, source],
                cacheDirectory: cache.string,
                packageIndex: packageIndex,
            )
            let session = try await runtime.session(
                .module(ProjectFixture.projectModule),
            )
            try await withSession(session) { session in
                try await session.set(resources.string, forKey: "resources_directory")
                try await checkBundledProject(in: session)
            }

            let published = try await ProjectFixture.directoryNames(at: cache.appending("bundles"))
            #expect(published.count == 1)
        }
    }
}

@Test
func wheelSelectionUsesInterpreterTagsAndDestinationMarkers() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.addPlatformWheels()
        try await fixture.writeRequirements("platformdep")

        for portable in [false, true] {
            try await fixture.withBundle(
                named: portable ? "portable.zip" : "local.zip",
                target: portable ? ["platform_machine": "other"] : [:],
            ) { session in
                _ = try await session.evaluate("from platformdep import VALUE")
                let value: String = try await session.get("VALUE")
                #expect(value == (portable ? "portable" : "native"))
            }
        }
    }
}

@Test
func offlineBundleUsesDestinationMarkersForRootsAndDependencies() async throws {
    try await ProjectFixture.withFixture { fixture in
        try await fixture.addConditionalDependency()
        try await fixture.writeRequirements("conditional; sys_platform == 'ios'")

        for (platform, system) in [("ios", "iOS"), ("linux", "Linux")] {
            try await fixture.withBundle(
                named: platform + ".zip",
                target: [
                    "os_name": "posix",
                    "sys_platform": platform,
                    "platform_system": system,
                    "platform_machine": "arm64",
                    "platform_release": "1",
                    "platform_version": "1",
                ],
            ) { session in
                _ = try await session.evaluate("""
                from importlib.util import find_spec
                included = find_spec("conditional") is not None and find_spec("sampleleaf") is not None
                """)
                #expect(try await session.get("included", as: Bool.self) == (platform == "ios"))
            }
        }
    }
}

private extension ProjectFixture {
    func withBundle(
        named name: String,
        target: [String: String],
        _ test: (Python::Session) async throws -> Void,
    ) async throws {
        let archive = root.appending(name).string
        try await runtime.bundle(project: project, targetEnvironment: target, to: archive)
        try await withSession(runtime.session(packages: [.archive(archive)]), test)
    }
}

private func buildProjectArchive(in fixture: ProjectFixture) async throws -> FilePath {
    let archive = fixture.root.appending("packages.zip")

    func buildArchive() async throws {
        try await fixture.runtime.bundle(
            project: fixture.project,
            module: ProjectFixture.projectModule,
            to: archive.string,
        )
    }

    try await buildArchive()
    let initial = try await FileSystem.shared.info(forFileAt: archive)

    try await buildArchive()
    let repeated = try await FileSystem.shared.info(forFileAt: archive)
    #expect(initial?.lastDataModificationTime == repeated?.lastDataModificationTime)

    return archive
}

private func checkBundledProject(in session: Python::Session) async throws {
    let execution = try await session.evaluate("""
    import inspect, pkgutil, tempfile
    from importlib.metadata import version, files as distribution_files, packages_distributions
    from importlib.resources import as_file, files
    from pathlib import Path

    assert version("sampledep") == "2.0"
    assert "sampledep" in packages_distributions()
    assert any(str(path).endswith("__init__.py") for path in distribution_files("sampledep"))

    assert Path(__file__).with_name("message.txt").read_text() == "embedded resource"
    assert "def answer" in inspect.getsource(answer)
    assert "helpers" in {name for _, name, _ in pkgutil.iter_modules(__path__)}

    tempfile.tempdir = resources_directory
    with as_file(files("\(ProjectFixture.projectModule)").joinpath("message.txt")) as resource:
        assert resource.read_text() == "embedded resource"
    answer()
    """)
    #expect(execution.output.stdout == "42\n")
}
