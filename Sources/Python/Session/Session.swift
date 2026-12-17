//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - Session

/// An interactive Python namespace with a local package environment.
public actor Session {
    public nonisolated let interpreter: Runtime.Interpreter

    nonisolated let history: History.Store?
    nonisolated let startup: Startup
    nonisolated let modules: [ModuleDefinition]

    nonisolated let operations: SerialOperations = .init()
    private nonisolated let activeExecution: Mutex<Interruption?> = .init(nil)
    private var generation: Interpreter.Generation?

    private let directory: Runtime.Path?
    private var importPaths: [Runtime.Path]
    private var environment: Environment?
    private var io: StandardIO.Descriptors?

    /// The current persistent or temporary package environment, when one exists.
    public var paths: Runtime.Paths.Environment? {
        environment?.paths
    }

    /// Output from startup. Reset clears it, and close preserves the last captured value.
    public private(set) var startupOutput: Output?

    init(
        interpreter: Runtime.Interpreter,
        directory: Runtime.Path?,
        importPaths: [Runtime.Path],
        modules: [ModuleDefinition],
        startup: Startup,
        history: History.Store?,
        io: StandardIO.Descriptors?,
        environment: sending Environment,
    ) {
        self.interpreter = interpreter
        self.history = history
        self.io = io
        self.startup = startup
        self.modules = modules

        self.directory = directory
        self.importPaths = importPaths
        self.environment = environment
    }

    isolated deinit {
        guard let cleanup = environment?.takeCleanup() else {
            return
        }

        let owner = generation
        Task { [io] in
            await owner?.close()
            withExtendedLifetime(io) {}
            await cleanup()
        }
    }

    // MARK: Package access

    var canReplacePackages: Bool {
        generation == nil && environment != nil
    }

    func requireEnvironment() throws -> Environment {
        guard let environment else {
            throw Failure.closed
        }
        return environment
    }

    // MARK: Session controls

    /// Includes startup and Swift callbacks. Operations waiting in the queue do not count.
    public nonisolated var isRunning: Bool {
        activeExecution.withLock { $0 != nil }
    }

    /// Discards the interpreter, its references and output history. Recorded inputs,
    /// numbering and outstanding reservations survive. You can change packages before
    /// the next execution starts a fresh interpreter.
    ///
    /// Resetting a main session throws and leaves the session unchanged.
    public nonisolated func reset(in context: Context? = nil) async throws {
        try await withOperation(in: context) { session in
            try Task.checkCancellation()
            guard session.interpreter == .subinterpreter else {
                throw Failure("The main Python interpreter cannot be reset. Start a new process.")
            }

            await session.closeInterpreter()
            session.startupOutput = nil
        }
    }

    /// Replaces the search paths and reloads invalidated source modules on their next import.
    /// If invalidation fails, the previous paths remain in use. Reset the session to replace
    /// a loaded module whose loader does not support invalidation.
    public nonisolated func replaceImportPaths(
        _ paths: [String],
        invalidatingModules modules: [String] = [],
        in context: Context? = nil,
    ) async throws {
        try await withExecution(in: context) { session, interruption in
            try await session.replaceImportPaths(paths, invalidating: modules, using: interruption)
        }
    }

    /// Finishes prior operations, invalidates references and releases the environment lease.
    /// The main interpreter lives until process exit and cannot be claimed again.
    /// From a callback, this schedules cleanup and returns so the callback can finish.
    /// Closing the callback's own session also interrupts the current execution.
    public nonisolated func close(in context: Context? = nil) async {
        let owner = CurrentContext.callbackOwner

        if let context {
            guard let origin = try? context.checkExecution() else {
                return
            }
            if context.belongs(to: self) {
                origin.interruption.request()
            }
        } else if owner === operations {
            activeExecution.withLock { $0 }?.request()
        }

        // Waiting here from a callback would block the operation that owns the reservation.
        await operations.drain(wait: context == nil && owner == nil) {
            await self.finishClose()
        }
    }

    private func closeInterpreter() async {
        await generation?.close()
        generation = nil
    }

    private func finishClose() async {
        await closeInterpreter()
        io = nil
        history?.close()

        await environment?.close()
        environment = nil
    }
}

// MARK: Session + Interpreter lifetime

extension Session {
    func withInterpreter<Result: Sendable>(
        interruption: Interruption,
        scope: any Sendable? = nil,
        evaluating evaluation: Evaluation? = nil,
        matching references: Reference.Store? = nil,
        startupIO: StandardIO.Descriptors? = nil,
        _ operation: @Sendable (borrowing Interpreter, Session.Operation) throws -> Result,
    ) async throws -> Result {
        let generation = try generation(for: references)

        // Failed startup can leave imports and native state in the main interpreter.
        // Drain callbacks before releasing the environment and prevent a second startup.
        defer {
            if interpreter == .main, self.generation == nil {
                await finishClose()
            }
        }

        let execution = try Operation(
            interruption: interruption,
            scope: scope,
            output: evaluation?.output,
        )
        return try await execution.run(on: generation, owner: operations, evaluating: evaluation) {
            try await startIfNeeded(generation, startupIO: startupIO, execution: execution)
            return try await generation.withInterpreter(matching: references) { interpreter in
                try operation(interpreter, execution)
            }
        }
    }

    private func generation(for references: Reference.Store?) throws -> Interpreter.Generation {
        if let generation {
            return generation
        }

        // A stale reference must never start a new interpreter after reset.
        guard references == nil else {
            throw Reference.wrongInterpreter()
        }
        return try Interpreter.Generation()
    }

    private func startIfNeeded(
        _ generation: Interpreter.Generation,
        startupIO: StandardIO.Descriptors?,
        execution: Session.Operation,
    ) async throws {
        guard self.generation == nil else {
            return
        }

        let packagePaths = try requireEnvironment().packageSources().map(\.string)
        startupOutput = try await generation.initialize(
            isMain: interpreter == .main,
            packagePaths: packagePaths,
            interruption: execution.interruption,
        ) { [importPaths, io] interpreter in
            try self.bootstrap(
                interpreter,
                importPaths: importPaths,
                io: io,
                startupIO: startupIO,
                execution: execution,
            )
        }
        self.generation = generation
    }
}

// MARK: Session + Import paths

extension Session {
    private func replaceImportPaths(
        _ paths: [String],
        invalidating modules: [String],
        using interruption: Interruption,
    ) async throws {
        let resolved = try paths.map(Runtime.Path.init)

        if generation != nil {
            let searchPaths = searchPaths(resolved)
            try await withInterpreter(interruption: interruption) { interpreter, execution in
                try interpreter.updateImports(
                    paths: searchPaths,
                    invalidatingModules: modules,
                    execution: execution,
                )
            }
        }

        // Keep the old paths if Python rejects any of the requested invalidations.
        importPaths = resolved
    }

    nonisolated func searchPaths(_ paths: [Runtime.Path]) -> [String] {
        var resolved = [String]()
        if let projectDirectory = startup.projectDirectory {
            resolved.append(projectDirectory)
        }
        if let directory {
            resolved.append(directory.string)
        }
        resolved.append(contentsOf: paths.lazy.map(\.string))
        return resolved
    }
}

// MARK: Session + Serialized execution

extension Session {
    nonisolated func withExecution<Result: Sendable>(
        in context: Context? = nil,
        _ operation: @Sendable (isolated Session, Interruption) async throws -> Result,
    ) async throws -> Result {
        try await withOperation(in: context) { session in
            try await session.execute { try await operation(session, $0) }
        }
    }

    func execute<Result: Sendable>(
        onInterruption: ((Swift::Result<Result, any Swift.Error>) -> Result)? = nil,
        _ operation: (Interruption) async throws -> Result,
    ) async throws -> Result {
        try Task.checkCancellation()

        let interruption = Interruption()
        activeExecution.withLock { $0 = interruption }
        defer { activeExecution.withLock { $0 = nil } }

        // The interpreter may block while a callback needs an available executor.
        return try await withTaskExecutorPreference(
            globalConcurrentExecutor,
            isolation: self,
        ) {
            try await interruption.run(onInterruption: onInterruption, operation)
        }
    }

    nonisolated func withOperation<Result: Sendable>(
        in context: Context? = nil,
        _ operation: @Sendable (isolated Session) async throws -> Result,
    ) async throws -> Result {
        try context?.checkExecution()

        return try await operations.withReservation(
            canWait: context == nil && CurrentContext.callbackOwner == nil,
        ) {
            try await CurrentContext.withoutExport {
                try await self.perform(operation)
            }
        }
    }

    private func perform<Result: Sendable>(
        _ operation: @Sendable (isolated Session) async throws -> Result,
    ) async throws -> Result {
        _ = try requireEnvironment()
        return try await operation(self)
    }
}
