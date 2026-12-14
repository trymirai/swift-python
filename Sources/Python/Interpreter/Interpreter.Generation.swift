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
            interpreter?.pThread.withAttached { _ in }
        }

        nonisolated func run<Result: Sendable>(
            interruption: Interruption,
            owner: SerialOperations,
            scope: any Sendable? = nil,
            output: Output.Handler? = nil,
            willPublish: Bool = false,
            _ operation: (Control) async throws -> Result,
        ) async throws -> Result {
            let control = try Control(
                interruption: interruption,
                scope: scope,
                output: output,
            )
            defer { control.close() }

            async let callbacks: Void = control.dispatch(owner: owner)
            let result = await interruption.outcome { try await operation(control) }

            await control.finishAccesses()
            let outcome = await settle(result, control: control)

            // With a host commit, cancellation stays open until Commit.seal().
            if !willPublish {
                interruption.finish()
            }

            await callbacks
            return try outcome.get()
        }

        // Joining children can block. Keep it on this interpreter's dedicated thread.
        private func settle<Result: Sendable>(
            _ result: Control.Outcome<Result>,
            control: Control,
        ) -> Control.Outcome<Result> {
            let children = control.subprocesses
            let outcome = Control.Outcome {
                let value = try result.get()
                try children.checkOpenPipes()
                return value
            }

            if case .failure = outcome {
                children.stop()
            }
            control.endCalls()

            // Always reap the children. An earlier evaluation failure takes precedence.
            do {
                try children.join()
            } catch {
                if case .success = outcome {
                    return .failure(error)
                }
            }
            return outcome
        }
    }
}

// MARK: Interpreter.Generation + Commands

extension Interpreter.Generation {
    func initialize(
        for session: Session,
        importPaths: [Runtime.Path],
        packages: [Runtime.Path],
        redirecting redirects: [Session.Stream: Runtime.Path],
        execution: Interpreter.Control,
    ) throws -> Output {
        try Task.checkCancellation()
        try execution.interruption.check()

        let opened = try Interpreter(
            session: session,
            execution: execution,
            importPaths: session.searchPaths(importPaths),
            packages: packages,
            scheduleRelease: { [weak self] in Task { await self?.releasePendingReferences() } },
        )

        let output = try opened.initialize(
            session.startup,
            importPaths: importPaths,
            redirecting: redirects,
            execution: execution,
        )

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
            try references?.requireSameGeneration(as: interpreter.pThread.storage.references)
            return try body(interpreter)
        case .none:
            throw Reference.wrongInterpreter()
        }
    }
}
