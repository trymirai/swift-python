//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Interpreter

// A session's interpreter and the operations that require its attached thread state.
struct Interpreter: ~Copyable {
    let pThread: PThread

    private let packagePaths: [String]

    init(
        session: Session,
        execution: Control,
        importPaths: [String],
        packages: [Runtime.Path],
        scheduleRelease: @escaping @Sendable () -> Void,
    ) throws {
        let pThread = try PThread(
            session: session,
            scheduleRelease: scheduleRelease,
        )

        let packagePaths = try pThread.withAttached(execution: execution) { attachment in
            try Object.check(
                CPython_WatchOperationContexts(),
                "Unable to track Python operation contexts.",
            )

            try Object.installImporter(in: attachment)

            let packagePaths = try Self.installPackages(packages, in: attachment)
            try Self.configureExecution(
                importPaths: Self.searchPaths(importPaths, packages: packagePaths),
                packagePaths: packagePaths,
                history: session.history,
                in: attachment,
            )

            try Self.cacheArrayType(in: attachment)
            try Self.installExports(session.modules, in: attachment)
            return packagePaths
        }

        self.pThread = consume pThread
        self.packagePaths = packagePaths
    }

    borrowing func updateImports(
        paths: [String],
        invalidatingModules modules: [String],
        execution: Interpreter.Control,
    ) throws {
        try pThread.withAttached(execution: execution) { attachment in
            let module = try Object.import(module: "_swift_python_runtime.imports", in: attachment)
            let searchPaths = Self.searchPaths(paths, packages: packagePaths)
            _ = try module(methodNamed: "update_imports")(searchPaths, modules)
        }
    }
}

private extension Interpreter {
    static func searchPaths(_ imports: [String], packages: [String]) -> [String] {
        // Package roots appear once, after every explicit import root.
        let packagePaths = Set(packages)
        var paths = imports.filter { !packagePaths.contains($0) }
        paths.append(contentsOf: packages)
        return paths
    }

    static func installPackages(
        _ packages: [Runtime.Path],
        in attachment: borrowing PThread.Attachment,
    ) throws -> [String] {
        let paths = packages.map(\.string)
        guard !paths.isEmpty else {
            return []
        }

        let module = try Object.import(module: "_swift_python_runtime.packages", in: attachment)
        _ = try module(methodNamed: "install")(paths)
        return paths
    }

    static func configureExecution(
        importPaths: [String],
        packagePaths: [String],
        history: Session.History.Store?,
        in attachment: borrowing PThread.Attachment,
    ) throws {
        let module = try executionModule(in: attachment)
        let configure = try module(methodNamed: "configure")

        let imports = try Object(encoding: importPaths, in: attachment)
        let packages = try Object(encoding: packagePaths, in: attachment)
        let limit = try Object(encoding: history?.configuration.outputs.limit, in: attachment)

        let reader: Object = if let history {
            try Object.makeFunction(history, in: attachment)
        } else {
            try Object(encoding: Value.none, in: attachment)
        }

        _ = unsafe try configure.callInterruptibly(
            [imports.pointer, packages.pointer, limit.pointer, reader.pointer],
        )
    }

    static func cacheArrayType(in attachment: borrowing PThread.Attachment) throws {
        let module = try Object.import(module: "array", in: attachment)
        let type = try module.value(forAttribute: "array")
        let storage = attachment.storage
        storage.arrayType = unsafe try storage.references.retain(type.pointer)
    }

    static func installExports(
        _ modules: [Module],
        in attachment: borrowing PThread.Attachment,
    ) throws {
        guard !modules.isEmpty else {
            return
        }

        let storage = attachment.storage
        let plan = try Module.Plan(modules)
        let registry = ClassRegistry(plan: plan)
        storage.classRegistry = registry

        let exports = try Object.import(module: "_swift_python_runtime.exports", in: attachment)
        let marker = try exports.value(forAttribute: "_DEFAULT")
        storage.defaultArgumentMarker = unsafe UInt(bitPattern: marker.pointer)

        let install = try exports(methodNamed: "install")
        let invoke = try Object.makeFunction(ExportDispatcher(plan.functions), in: attachment)
        let metadata = try Object(encoding: plan.metadata, in: attachment)

        _ = try install(metadata, invoke)
        registry.finishInstallation()
    }
}
