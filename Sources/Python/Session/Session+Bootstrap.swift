//
//  Created by Anton Spivak
//

internal import libcpython

extension Session {
    // The generation only publishes its interpreter after this entire sequence succeeds.
    nonisolated func bootstrap(
        _ interpreter: borrowing Interpreter,
        importPaths: [Runtime.Path],
        redirecting redirects: [Stream: Runtime.Path],
        execution: Operation,
    ) throws -> Output {
        interpreter.storage.references.bind(to: self)
        try interpreter.configure(
            importPaths: searchPaths(importPaths),
            history: history,
            modules: modules,
            execution: execution,
        )
        return try interpreter.initialize(
            startup,
            importPaths: importPaths,
            redirecting: redirects,
            execution: execution,
        )
    }
}

extension Interpreter {
    fileprivate borrowing func configure(
        importPaths: [String],
        history: Session.History.Store?,
        modules: [ModuleDefinition],
        execution: Session.Operation,
    ) throws {
        try withAttached(execution: execution) { attachment in
            try Object.check(
                CPython_WatchOperationContexts(),
                "Unable to track Python operation contexts.",
            )
            try Object.installImporter(in: attachment)
            try Self.installPackages(packagePaths, in: attachment)
            try Self.configureExecution(
                importPaths: Self.searchPaths(importPaths, packages: packagePaths),
                packagePaths: packagePaths,
                history: history,
                in: attachment,
            )
            try Self.cacheArrayType(in: attachment)
            if !modules.isEmpty {
                try ExportPlan(modules).install(in: attachment)
            }
        }
    }

    borrowing func updateImports(
        paths: [String],
        invalidatingModules modules: [String],
        execution: Session.Operation,
    ) throws {
        try withAttached(execution: execution) { attachment in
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
        _ paths: [String],
        in attachment: borrowing Interpreter.Attachment,
    ) throws {
        guard !paths.isEmpty else {
            return
        }
        let module = try Object.import(module: "_swift_python_runtime.packages", in: attachment)
        _ = try module(methodNamed: "install")(paths)
    }

    static func configureExecution(
        importPaths: [String],
        packagePaths: [String],
        history: Session.History.Store?,
        in attachment: borrowing Interpreter.Attachment,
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

    static func cacheArrayType(in attachment: borrowing Interpreter.Attachment) throws {
        let module = try Object.import(module: "array", in: attachment)
        let type = try module.value(forAttribute: "array")
        let storage = attachment.storage
        storage.arrayType = unsafe try storage.references.retain(type.pointer)
    }
}
