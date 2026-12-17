//
//  Created by Anton Spivak
//

public extension Session {
    /// Evaluates an interactive block with top-level await.
    ///
    /// Blocks and package operations share a queue. Interrupted blocks wait for Swift callbacks
    /// to finish before returning. Cancel the calling task to interrupt the execution.
    ///
    /// Pass `io` to replace the session's streams for this block. Implicit startup
    /// still uses the session defaults. The output callback receives text in either case.
    ///
    /// Sessions with history record each block by default. Pass `history: nil` to skip
    /// `In`, `Out`, and numbering for this block. A path or reservation requires history.
    /// Submitting the block consumes its reservation even if the queue wait is cancelled.
    ///
    /// The scope is available to Swift exports during the block.
    nonisolated func evaluate(
        _ source: String,
        scope: any Sendable? = nil,
        filename: String? = nil,
        history: History.Entry? = .init(),
        io: StandardIO? = nil,
        in context: Context? = nil,
        _ output: (@Sendable (Output.Stream, String) -> Void)? = nil,
    ) async throws -> Execution {
        try await run(
            .interactive(source),
            in: context,
            scope: scope,
            filename: filename,
            history: history,
            io: io,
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
        history: History.Entry? = .init(),
        io: StandardIO? = nil,
        in context: Context? = nil,
        committing: @escaping @Sendable (Commit) async throws -> Void,
        output: (@Sendable (Output.Stream, String) -> Void)? = nil,
    ) async throws -> Execution {
        try await run(
            .interactive(source),
            in: context,
            scope: scope,
            filename: filename,
            history: history,
            io: io,
            output: output,
            committing: committing,
        )
    }

    /// Runs startup once per interpreter generation. An explicit `io` applies only to startup.
    nonisolated func initialize(
        scope: any Sendable? = nil,
        io: StandardIO? = nil,
        in context: Context? = nil,
    ) async throws {
        try await withExecution(in: context) { session, interruption in
            guard session.startupOutput == nil else {
                return
            }
            let io = try io.map(StandardIO.Descriptors.init)
            defer { withExtendedLifetime(io) {} }
            try await session.withInterpreter(
                interruption: interruption,
                scope: scope,
                startupIO: io,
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
        history: History.Entry? = nil,
        io: StandardIO? = nil,
        output: Output.Handler?,
        committing: (@Sendable (Commit) async throws -> Void)? = nil,
    ) async throws -> Execution {
        let historyRequest = try History.Request(
            source: source,
            entry: history,
            store: self.history,
        )

        return try await withOperation(in: context) { session in
            // A cancelled write can still have a history number. Read it after recording ends.
            var number = historyRequest?.reservedNumber
            return try await session.execute(
                onInterruption: { Self.interruptedExecution($0, number: number) },
                { interruption in
                    // Keep the copies through Python execution and all outstanding callbacks.
                    let io = try io.map(StandardIO.Descriptors.init)
                    defer { withExtendedLifetime(io) {} }
                    try await historyRequest?.record(number: &number)

                    let request = Interpreter.EvaluationRequest(
                        source: source,
                        number: number,
                        filename: filename,
                        io: io,
                    )
                    let evaluation = Evaluation(
                        number: number,
                        output: output,
                        committing: committing,
                    )
                    return try await session.withInterpreter(
                        interruption: interruption,
                        scope: scope,
                        evaluating: evaluation,
                    ) { interpreter, execution in
                        let output = try interpreter.evaluate(request, execution: execution)
                        return Execution(output: output, end: .finished, number: request.number)
                    }
                },
            )
        }
    }

    struct Evaluation: Sendable {
        let number: Int?
        let output: Output.Handler?
        let committing: Operation.Publication?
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
