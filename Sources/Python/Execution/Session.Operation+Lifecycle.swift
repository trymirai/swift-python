//
//  Created by Anton Spivak
//

extension Session.Operation {
    typealias Publication = @Sendable (Session.Commit) async throws -> Void

    // Callback dispatch, native accesses and Python execution share a single lifetime.
    func run<Result: Sendable>(
        on generation: Interpreter.Generation,
        owner: SerialOperations,
        evaluating evaluation: Session.Evaluation?,
        _ body: () async throws -> Result,
    ) async throws -> Result {
        async let callbacks: Void = dispatch(owner: owner)
        let result = await interruption.outcome(body)
        await finishAccesses()
        let outcome = await settle(result, on: generation)

        // A host commit keeps cancellation open until the host seals publication.
        if evaluation?.committing == nil {
            interruption.finish()
        }
        await callbacks
        close()

        let value: Result
        do {
            value = try outcome.get()
        } catch var failure as Failure where failure.output != nil && evaluation != nil {
            // Implicit startup failures carry the number of the attempted block.
            failure.number = evaluation?.number
            throw failure
        }
        if let committing = evaluation?.committing {
            try await Session.Commit.publish(on: owner, using: interruption, committing)
        }
        return value
    }

    // Joining children can block. Keep it on this interpreter's dedicated thread.
    private func settle<Result: Sendable>(
        _ result: Outcome<Result>,
        on generation: isolated Interpreter.Generation,
    ) -> Outcome<Result> {
        let children = subprocesses
        let outcome = Outcome {
            let value = try result.get()
            try children.checkOpenPipes()
            return value
        }

        if case .failure = outcome {
            children.stop()
        }
        endCalls()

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

// MARK: - Session.Commit

public extension Session {
    struct Commit: Sendable {
        private weak var interruption: Interruption?

        /// Seals the execution for publication. Throws if cancelled or used after publication.
        public func seal() throws {
            guard let interruption else {
                throw Failure.closed
            }
            try interruption.sealPublication()
        }

        fileprivate static func publish(
            on owner: SerialOperations,
            using interruption: Interruption,
            _ body: @Sendable (Commit) async throws -> Void,
        ) async throws {
            do {
                try await CurrentContext.withCallback(on: owner) {
                    try await interruption.withPublication {
                        try await body(Commit(interruption: interruption))
                    }
                    try interruption.seal()
                }
            } catch where interruption.isInterrupted {
                // Return the completed block so cancellation can preserve its captured output.
            }
        }
    }
}
