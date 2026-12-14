//
//  Created by Anton Spivak
//

public extension Session {
    /// Runs on this session's interpreter thread in queue order.
    /// Scoped Python objects and views cannot escape the closure or cross an await.
    nonisolated func enqueue<R: Sendable & ~Copyable>(
        in context: Context? = nil,
        scope: any Sendable? = nil,
        _ body: @Sendable (borrowing Context) throws -> R,
    ) async throws -> R {
        try await enqueue(generation: nil, in: context, scope: scope, body)
    }
}

extension Session {
    nonisolated func enqueue<R: Sendable & ~Copyable>(
        generation: Reference.Store?,
        in context: Context? = nil,
        scope: any Sendable? = nil,
        _ body: @Sendable (borrowing Context) throws -> R,
    ) async throws -> R {
        let result = try await withAttachment(
            generation: generation,
            in: context,
            scope: scope,
        ) { attachment in
            Session.Transfer(try body(attachment.context))
        }
        return result.take()
    }

    nonisolated func withAttachment<Result: Sendable>(
        generation: Reference.Store? = nil,
        in parent: Context?,
        scope: any Sendable?,
        _ body: @Sendable (borrowing PThread.Attachment) throws -> Result,
    ) async throws -> Result {
        try await withExecution(in: parent) { session, interruption in
            try await session.withInterpreter(
                interruption: interruption,
                scope: scope,
                matching: generation,
            ) { interpreter, execution in
                try interpreter.pThread.withAttached(execution: execution, body)
            }
        }
    }
}
