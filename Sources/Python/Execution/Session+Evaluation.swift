//
//  Created by Anton Spivak
//

public import SystemPackage

public extension Session {
    /// Evaluates an interactive block with top-level await.
    ///
    /// Blocks and package operations share a queue. Interrupted blocks wait for Swift callbacks
    /// to finish before returning. Cancel the calling task to interrupt the execution.
    ///
    /// Standard output and error redirections append to absolute paths for this block.
    /// A source redirection saves recorded input to a new file. Implicit startup captures
    /// its own output.
    ///
    /// Set `recordingHistory` to false to exclude a block from `In`, `Out`, and numbering.
    /// An explicit reservation supplies the history number and requires `recordingHistory`.
    /// It is consumed before queue admission, including when that wait is cancelled.
    ///
    /// The scope is available to Swift exports during the block.
    nonisolated func evaluate(
        _ source: String,
        scope: any Sendable? = nil,
        filename: String? = nil,
        recordingHistory: Bool = true,
        reservation: Reservation? = nil,
        redirecting redirects: [Stream: FilePath] = [:],
        in context: Context? = nil,
        _ output: (@Sendable (Output.Stream, String) -> Void)? = nil,
    ) async throws -> Execution {
        try await run(
            .interactive(source),
            in: context,
            scope: scope,
            filename: filename,
            recordingHistory: recordingHistory,
            reservation: reservation,
            redirecting: redirects,
            output: output,
        )
    }

    /// Calls the host after a successful block and its Swift callbacks finish.
    /// Call `Commit.seal()` immediately before publishing external changes.
    /// If publication fails after sealing, restore those changes before throwing.
    nonisolated func evaluate(
        _ source: String,
        scope: any Sendable? = nil,
        filename: String? = nil,
        recordingHistory: Bool = true,
        reservation: Reservation? = nil,
        redirecting redirects: [Stream: FilePath] = [:],
        in context: Context? = nil,
        committing: @escaping @Sendable (Commit) async throws -> Void,
        output: (@Sendable (Output.Stream, String) -> Void)? = nil,
    ) async throws -> Execution {
        try await run(
            .interactive(source),
            in: context,
            scope: scope,
            filename: filename,
            recordingHistory: recordingHistory,
            reservation: reservation,
            redirecting: redirects,
            output: output,
            committing: committing,
        )
    }

    /// Runs startup once per interpreter generation. Redirections apply only to startup.
    nonisolated func initialize(
        scope: any Sendable? = nil,
        redirecting redirects: [Stream: FilePath] = [:],
        in context: Context? = nil,
    ) async throws {
        try await withExecution(in: context) { session, interruption in
            let redirects = try redirects.mapValues(Runtime.Path.init)
            guard session.startupOutput == nil else {
                return
            }
            try await session.withInterpreter(
                interruption: interruption,
                scope: scope,
                redirectingStartup: redirects,
            ) { _, _ in }
        }
    }
}

extension Session {
    nonisolated func run(
        _ source: Interpreter.Source,
        in context: Context? = nil,
        scope: any Sendable?,
        filename: String?,
        recordingHistory: Bool = true,
        reservation: Reservation? = nil,
        redirecting redirects: [Stream: FilePath],
        output: Output.Handler?,
        committing: (@Sendable (Commit) async throws -> Void)? = nil,
    ) async throws -> Execution {
        let historyRequest = try History.Request(
            source: source,
            enabled: recordingHistory,
            reservation: reservation,
            history: history,
        )

        return try await withOperation(in: context) { session in
            // A cancelled write can still have a history number. Read it after recording ends.
            var number = historyRequest?.reservedNumber
            return try await session.execute(
                onInterruption: { Self.interruptedExecution($0, number: number) },
                { interruption in
                    let redirects = try redirects.mapValues(Runtime.Path.init)
                    try await historyRequest?.record(redirecting: redirects, number: &number)

                    let request = Interpreter.EvaluationRequest(
                        source: source,
                        number: number,
                        filename: filename,
                        redirects: redirects,
                    )
                    return try await session.evaluate(
                        request,
                        scope: scope,
                        output: output,
                        interruption: interruption,
                        committing: committing,
                    )
                },
            )
        }
    }

    private func evaluate(
        _ request: Interpreter.EvaluationRequest,
        scope: any Sendable?,
        output: Output.Handler?,
        interruption: Interruption,
        committing: (@Sendable (Commit) async throws -> Void)?,
    ) async throws -> Execution {
        let result: Execution
        do {
            result = try await withInterpreter(
                interruption: interruption,
                scope: scope,
                output: output,
                willPublish: committing != nil,
            ) { interpreter, execution in
                let output = try interpreter.evaluate(request, execution: execution)
                return Execution(output: output, end: .finished, number: request.number)
            }
        } catch var failure as Failure where failure.output != nil {
            // Implicit startup can fail before reaching the numbered block.
            failure.number = request.number
            throw failure
        }

        if let committing {
            try await Commit.publish(on: operations, using: interruption, committing)
        }
        return result
    }
}

private extension Session {
    static func interruptedExecution(
        _ result: Swift::Result<Execution, any Swift.Error>,
        number: Int?,
    ) -> Execution {
        let captured: Output = switch result {
        case let .success(execution):
            execution.output
        case let .failure(failure as Failure):
            failure.output ?? .empty
        case .failure:
            .empty
        }

        return Execution(output: captured, end: .stopped, number: number)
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
