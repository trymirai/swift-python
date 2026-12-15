//
//  Created by Anton Spivak
//

// MARK: - Interpreter.Generation

extension Interpreter {
    // One executor owns the interpreter from startup through its final DECREF.
    actor Generation {
        private nonisolated let executor: Executor
        private var interpreter: Interpreter?

        nonisolated var unownedExecutor: UnownedSerialExecutor {
            unsafe executor.asUnownedSerialExecutor()
        }

        init() throws {
            self.executor = try Executor()
        }

        isolated deinit {
            interpreter = nil
            executor.finish()
        }

        func close() {
            interpreter = nil
        }

        private func releasePendingReferences() {
            // Attaching drains any releases queued by Reference.Store.
            interpreter?.withAttached { _ in }
        }
    }
}

// MARK: Interpreter.Generation + Commands

extension Interpreter.Generation {
    func initialize(
        isMain: Bool,
        packagePaths: [String],
        interruption: Interruption,
        configure: @Sendable (borrowing Interpreter) throws -> Output,
    ) throws -> Output {
        try Task.checkCancellation()
        try interruption.check()

        let opened = try Interpreter(
            isMain: isMain,
            packagePaths: packagePaths,
            scheduleRelease: { [weak self] in Task { await self?.releasePendingReferences() } },
        )
        let output = try configure(opened)

        // A failed startup must leave the generation uninitialized.
        interpreter = consume opened
        return output
    }

    func withInterpreter<Result: Sendable>(
        matching references: Reference.Store?,
        _ body: @Sendable (borrowing Interpreter) throws -> Result,
    ) throws -> Result {
        switch interpreter {
        case let .some(interpreter):
            try references?.requireSameGeneration(as: interpreter.storage.references)
            return try body(interpreter)
        case .none:
            throw Reference.wrongInterpreter()
        }
    }
}
