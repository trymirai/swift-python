//
//  Created by Anton Spivak
//

import Synchronization

public extension Runtime {
    /// The CPython interpreter used by a session in the calling process.
    enum Interpreter: Sendable, Equatable {
        /// A fresh interpreter with its own GIL. Reset creates another on the next call.
        case subinterpreter

        /// The process's main interpreter. Only one session can use it per process lifetime.
        case main
    }

    /// Prepares dependencies and returns a session that starts Python on first use.
    ///
    /// Use `.main` for native modules that require the main interpreter. The process can
    /// create only one such session, even across runtimes. Closing it never releases the claim.
    /// Failed startup closes the session because Python may already hold user state.
    ///
    /// Call `Session.initialize` to run startup explicitly. Reuse `environmentDirectory`
    /// across sessions to keep local packages. Pass `io` to connect Python's standard
    /// streams to host descriptors. Omit it for the default capture behavior.
    ///
    /// A project supplies dependencies through `requirements.txt` or `pyproject.toml` at its root.
    /// Local installations take precedence over session packages, followed by the
    /// runtime's packages. A project with an empty `packages` list uses its
    /// `site-packages` directory or the matching site-packages in its `.venv`.
    /// The first source of each distribution supplies its version. Incompatible
    /// requirements fail during preparation.
    ///
    /// Python runs in the calling process with its filesystem access. The directory and
    /// import paths affect module lookup. Relative file paths use the process working directory.
    func session(
        _ startup: Session.Startup = .source(""),
        interpreter: Interpreter = .subinterpreter,
        directory: String? = nil,
        environmentDirectory: String? = nil,
        packages: [PackageSource] = [],
        importPaths: [String] = [],
        modules: [any ModuleHost.Type] = [],
        history: Session.History? = nil,
        io: Session.StandardIO? = nil,
    ) async throws -> Session {
        try await session(
            startup,
            interpreter: interpreter,
            directory: directory,
            environmentDirectory: environmentDirectory,
            packages: packages,
            importPaths: importPaths,
            moduleDefinitions: ModuleDefinition.Catalog.resolve(modules),
            history: history,
            io: io,
        )
    }

    /// Uses the requirements and package sources captured by `prepare`.
    /// Project source files remain live. Call `session.packages.resolve()` to reread requirements.
    ///
    /// A missing `module` selects the first project package. The same process-wide limit
    /// applies to `.main` sessions created from prepared resources. As with source sessions,
    /// `io` sets the standard streams for the lifetime of the session.
    func session(
        _ resources: ProjectResources,
        module: String? = nil,
        interpreter: Interpreter = .subinterpreter,
        directory: String? = nil,
        environmentDirectory: String? = nil,
        importPaths: [String] = [],
        modules: [any ModuleHost.Type] = [],
        history: Session.History? = nil,
        io: Session.StandardIO? = nil,
    ) async throws -> Session {
        try await session(
            .project(directory: resources.project.string, module: module),
            interpreter: interpreter,
            directory: directory,
            environmentDirectory: environmentDirectory,
            packages: resources.sources,
            importPaths: importPaths,
            moduleDefinitions: ModuleDefinition.Catalog.resolve(modules),
            history: history,
            io: io,
            prepared: resources,
        )
    }
}

extension Runtime {
    // Relaxed ordering is enough because this flag publishes no session data.
    private static let mainSessionClaimed: Atomic<Bool> = .init(false)

    package func session(
        _ startup: Session.Startup = .source(""),
        interpreter: Interpreter = .subinterpreter,
        directory: String? = nil,
        environmentDirectory: String? = nil,
        packages: [PackageSource] = [],
        importPaths: [String] = [],
        moduleDefinitions: [ModuleDefinition],
        history: Session.History? = nil,
        io: Session.StandardIO? = nil,
        requirements: [String] = [],
        prepared: ProjectResources? = nil,
    ) async throws -> Session {
        let directory = try directory.map(Path.init)
        let environmentDirectory = try environmentDirectory.map(Path.init)
        let packages = try packages.map { try $0.resolved() }
        let importPaths = try importPaths.map(Path.init)
        let history = try history.map(Session.History.Store.init)
        let io = try io.map(Session.StandardIO.Descriptors.init)

        let environment = Environment(
            directory: environmentDirectory,
            projectDirectory: try startup.projectDirectory.map(Path.init),
            requirements: requirements,
            sessionPackages: packages,
            packaging: packaging,
        )

        try await Self.prepare(environment, for: interpreter, using: prepared)

        return Session(
            interpreter: interpreter,
            directory: directory,
            importPaths: importPaths,
            modules: moduleDefinitions,
            startup: startup,
            history: history,
            io: io,
            environment: environment,
        )
    }

    private static func prepare(
        _ environment: Environment,
        for interpreter: Interpreter,
        using resources: ProjectResources?,
    ) async throws {
        let claimsMain = interpreter == .main
        if claimsMain, mainSessionClaimed.exchange(true, ordering: .relaxed) {
            throw Failure("Only one session per process can use the main Python interpreter.")
        }

        do {
            try await environment.prepare(resources)
        } catch {
            // The caller never received a session and Python hasn't run startup.
            if claimsMain {
                mainSessionClaimed.store(false, ordering: .relaxed)
            }
            throw error
        }
    }
}
