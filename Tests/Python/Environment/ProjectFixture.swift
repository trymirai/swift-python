//
//  Created by Anton Spivak
//

import _NIOFileSystem
import Python
import SystemPackage

struct ProjectFixture {
    static let projectModule: String = "assistant"

    let root: FilePath

    let runtime: Python::Runtime
    private let builder: Python::Session

    var project: String {
        root.appending("project").string
    }

    var projectStartup: Python::Session.Startup {
        .project(directory: project, module: Self.projectModule)
    }

    var preparations: FilePath {
        root.appending("shared")
    }

    var cacheDirectory: FilePath {
        root.appending("cache")
    }

    var environmentRoot: FilePath {
        root.appending("environment")
    }

    var environment: String {
        environmentRoot.string
    }

    var manifest: FilePath {
        environmentRoot.appending("environment.json")
    }

    // MARK: Session fixtures

    static func withFixture(_ test: @Sendable (Self) async throws -> Void) async throws {
        try await withTemporaryDirectory { root in
            let builderRuntime = try await Python::Runtime(
                cacheDirectory: root.appending("fixture-cache").string,
            )
            let builder = try await builderRuntime.session()

            // Keep fixture creation in its own interpreter while sessions consume the artifacts.
            try await withSession(builder) { builder in
                try await builder.set(root.string, forKey: "root_path")
                _ = try await builder.evaluate(Self.setup)

                let runtime = try await makeRuntime(at: root, using: builder)
                try await test(Self(root: root, runtime: runtime, builder: builder))
            }
        }
    }

    func withProject(
        environmentDirectory: String? = nil,
        _ test: (Python::Session) async throws -> Void,
    ) async throws {
        try await withSession(
            runtime.session(
                projectStartup,
                environmentDirectory: environmentDirectory ?? environment,
            ),
            test,
        )
    }

    func prepareResources(
        using runtime: Python::Runtime? = nil,
        packages: [Python::Runtime.PackageSource] = [],
        update: Bool = false,
    ) async throws -> Python::Runtime.ProjectResources {
        try await (runtime ?? self.runtime).prepare(
            project: project,
            in: preparations.string,
            packages: packages,
            update: update,
        )
    }

    func rebuildRuntime() async throws -> Python::Runtime {
        try await Self.makeRuntime(at: root, using: builder)
    }

    // MARK: Package artifacts

    func readManifest(at path: FilePath? = nil) async throws -> [UInt8] {
        try await [UInt8](contentsOf: path ?? manifest, maximumSizeAllowed: .unlimited)
    }

    func addPlatformWheels() async throws {
        _ = try await builder.evaluate("""
        from _swift_python_runtime.packages import installation_tools
        installation_tools()
        from packaging.tags import sys_tags

        wheel("platformdep", "1.0", "VALUE = 'portable'")
        wheel("platformdep", "1.0", "VALUE = 'native'", tag=str(next(sys_tags())))
        wheel("platformdep", "2.0", "VALUE = 'incompatible'", tag="cp39-cp39-win32")
        """)
    }

    func addConditionalDependency() async throws {
        _ = try await builder.evaluate("""
        wheel("conditional", "1.0", "pass", ("sampleleaf; sys_platform == 'ios'",))
        """)
    }

    func addDependencyUpdate() async throws {
        _ = try await builder.evaluate(#"wheel('sampledep', '2.0', 'VALUE = 2\n')"#)
    }

    func addConflictingDependency() async throws {
        _ = try await builder.evaluate(#"""
        wheel("sampleconflict", "1.0", "VALUE = 9\n", path="sampledep/__init__.py")
        """#)
    }

    func addSharedPackageWheels() async throws {
        _ = try await builder.evaluate(#"""
        wheel('sharedbase', '2.0', 'VALUE = 22\n')
        wheel('sharedbase', '3.0', 'VALUE = 33\n')
        """#)
    }

    func takeIndexOffline() async throws {
        try await FileSystem.shared.moveItem(
            at: root.appending("simple"),
            to: root.appending("offline"),
        )
    }

    // MARK: Project sources

    func enableAsyncProjectStartup() async throws {
        let source = FilePath(project).appending("\(Self.projectModule)/__init__.py")
        let prefix = "import asyncio\nawait asyncio.sleep(0)\n"
        let startup = prefix + (try await readText(at: source))

        try await startup.write(toFileAt: source, options: .newFile(replaceExisting: true))
    }

    func prepareProjectVirtualEnvironment() async throws {
        _ = try await builder.evaluate(#"""
        import sys

        version = f"python{sys.version_info.major}.{sys.version_info.minor}"
        packages = root / "project" / ".venv" / "lib" / version / "site-packages"
        write_base(packages, "2.0", 27)
        """#)
    }

    func preparePackageSource(
        _ name: String,
        version: String,
        value: Int,
        archived: Bool = false,
    ) async throws -> Python::Runtime.PackageSource {
        let path = root.appending(name + (archived ? ".zip" : "")).string

        try await builder.set(path, forKey: "source_path")
        try await builder.set(version, forKey: "source_version")
        try await builder.set(value, forKey: "source_value")
        _ = try await builder.evaluate(
            "write_base(Path(source_path), source_version, source_value)",
        )
        return archived ? .archive(path) : .directory(path)
    }

    // MARK: Fixture files

    func writeRequirements(_ source: String) async throws {
        try await write(source, to: "project/requirements.txt")
    }

    @discardableResult
    func write(_ source: String, to name: String) async throws -> String {
        let path = root.appending(name)
        try await source.write(toFileAt: path, options: .newFile(replaceExisting: true))
        return path.string
    }

    func fileURL(for name: String) async throws -> String {
        try await Self.fileURL(for: root.appending(name), using: builder)
    }

    static func directoryNames(at path: FilePath) async throws -> Set<FilePath.Component> {
        try await FileSystem.shared.withDirectoryHandle(atPath: path) { handle in
            var names = Set<FilePath.Component>()
            for try await entry in handle.listContents() {
                names.insert(entry.name)
            }
            return names
        }
    }

    static func unpackedWheels(
        in cache: Python::Runtime.Paths,
    ) async throws -> Set<FilePath.Component> {
        var unpacked = Set<FilePath.Component>()
        for digest in try await directoryNames(at: cache.wheelsDirectory) {
            let packages = cache.wheelPackagesDirectory(digest: digest.string)
            if try await FileSystem.shared.info(forFileAt: packages)?.type == .directory {
                unpacked.insert(digest)
            }
        }
        return unpacked
    }

    // MARK: Runtime configuration

    private static func fileURL(
        for path: FilePath,
        using builder: Python::Session,
    ) async throws -> String {
        try await builder.enqueue { context in
            let pathlib = try context.import(module: "pathlib")
            let file = try pathlib(methodNamed: "Path")(path.string)
            return try file(methodNamed: "as_uri")().decode(as: String.self)
        }
    }

    private static func makeRuntime(
        at root: FilePath,
        using builder: Python::Session,
    ) async throws -> Python::Runtime {
        try await Python::Runtime(
            packages: [.directory(root.appending("global").string)],
            cacheDirectory: root.appending("cache").string,
            packageIndex: fileURL(for: root.appending("simple"), using: builder),
        )
    }

    // MARK: Fixture source

    private static let setup = #"""
    import base64
    import csv
    import hashlib
    import io
    import json
    import zipfile
    from pathlib import Path

    root = Path(root_path)

    def distribution_metadata(name, version, requires=()):
        headers = f"Metadata-Version: 2.4\nName: {name}\nVersion: {version}\n"
        dependencies = "".join(f"Requires-Dist: {requirement}\n" for requirement in requires)
        return (headers + dependencies).encode()

    def wheel_metadata(tag):
        pure = str(tag.endswith("-any")).lower()
        return f"Wheel-Version: 1.0\nRoot-Is-Purelib: {pure}\nTag: {tag}\n".encode()

    def write_record(files, metadata):
        records = io.StringIO()
        writer = csv.writer(records)
        for member, data in files.items():
            digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode()
            writer.writerow((member, "sha256=" + digest, len(data)))

        writer.writerow((f"{metadata}/RECORD", "", ""))
        files[f"{metadata}/RECORD"] = records.getvalue().encode()

    def index_wheel(name, target):
        index = root / "simple" / name / "index.json"
        index.parent.mkdir(parents=True, exist_ok=True)
        data = {"meta": {"api-version": "1.0"}, "files": []}
        if index.exists():
            data = json.loads(index.read_text())

        data["files"].append({
            "filename": target.name,
            "url": target.as_uri(),
            "hashes": {"sha256": hashlib.sha256(target.read_bytes()).hexdigest()},
        })
        index.write_text(json.dumps(data))

    def write_zip(target, files):
        with zipfile.ZipFile(target, "w") as archive:
            for member, data in files.items():
                archive.writestr(member, data)

    def wheel(name, version, source, requires=(), path=None, extra_files=None, tag="py3-none-any"):
        filename = f"{name}-{version}-{tag}.whl"
        metadata = f"{name}-{version}.dist-info"
        files = {
            path or f"{name}/__init__.py": source.encode(),
            f"{metadata}/METADATA": distribution_metadata(name, version, requires),
            f"{metadata}/WHEEL": wheel_metadata(tag),
        }
        if extra_files:
            files.update(extra_files)
        write_record(files, metadata)

        target = root / filename
        write_zip(target, files)
        index_wheel(name, target)

    def write_project():
        project = root / "project"
        package = project / "\#(projectModule)"
        package.mkdir(parents=True)

        (project / "pyproject.toml").write_text(
            '[project]\nname = "test-assistant"\nversion = "1.0"\ndependencies = ["sampledep>=1"]\n'
        )
        (package / "__init__.py").write_text(
            'import sampledep\nfrom .helpers import plus\ncounter = 40\n'
            'def answer():\n    return plus(counter, sampledep.VALUE)\nprint("ready")\n'
        )
        (package / "helpers.py").write_text('def plus(left, right):\n    return left + right\n')
        (package / "message.txt").write_text("embedded resource")

    def write_directory(base, files):
        for member, data in files.items():
            file = base / member
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_bytes(data)

    def write_base(base, version, value, legacy=False):
        metadata = f"sharedbase-{version}.dist-info"
        files = {
            "sharedbase/__init__.py": f"VALUE = {value}\n".encode(),
            f"{metadata}/METADATA": distribution_metadata("sharedbase", version),
        }
        if legacy:
            files["sharedbase_old.py"] = b"VALUE = 17\n"
        write_record(files, metadata)

        if base.suffix == ".zip":
            write_zip(base, files)
        else:
            write_directory(base, files)

    wheel("sampleleaf", "1.0", "VALUE = 1\n")
    wheel(
        "sampledep", "1.0", "from sampleleaf import VALUE\n", ("sampleleaf>=1",),
        extra_files={"sampledep-1.0.data/data/share/sampledep.txt": b"embedded asset"},
    )
    wheel("sampleextra", "1.0", "VALUE = 9\n")
    wheel("sampleplugin", "1.0", "VALUE = 10\n", ("sampledep>=1",), path="sampledep/plugin.py")

    write_project()
    write_base(root / "global", "1.0", 17, legacy=True)
    (root / "global" / "unrelated.py").write_text("VALUE = 19\n")
    """#
}
