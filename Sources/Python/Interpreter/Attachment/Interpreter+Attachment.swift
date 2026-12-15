//
//  Created by Anton Spivak
//

extension Interpreter {
    borrowing func withAttached<Result: Sendable & ~Copyable>(
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        try withScope(execution: nil) { _ in try withCurrentAttachment(body) }
    }

    borrowing func withAttached<Result: Sendable & ~Copyable>(
        execution: Session.Operation,
        _ body: (borrowing Attachment) throws -> Result,
    ) throws -> Result {
        try withScope(execution: execution) { scope in
            try scope.withEvaluation { try withCurrentAttachment(body) }
        }
    }

    private borrowing func withCurrentAttachment<Result: ~Copyable>(
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        storage.releasePendingReferences()
        return try Self.withAttachment(to: storage, body)
    }

    private borrowing func withScope<Result: ~Copyable>(
        execution: Session.Operation?,
        _ body: (Scope) throws -> Result,
    ) rethrows -> Result {
        try withThreadState {
            try Scope.run(storage: storage, execution: execution, body)
        }
    }

    // CPython enters Swift callbacks with the originating state already attached.
    // This scope borrows that attachment without releasing it on return.
    @unsafe
    static func withCallbackAttachment<Result>(
        _ body: (borrowing Attachment) throws -> Result,
    ) throws -> Result {
        let storage = try Interpreter.Storage.requireCurrent()
        return try withAttachment(to: storage, body)
    }

    private static func withAttachment<Result: ~Copyable>(
        to storage: Interpreter.Storage,
        _ body: (borrowing Attachment) throws -> Result,
    ) rethrows -> Result {
        guard let scope = Scope.current else {
            preconditionFailure("Missing Python attachment scope.")
        }
        return try scope.withConstructionScope { try body(Attachment(storage)) }
    }
}

// MARK: - Interpreter.Attachment

extension Interpreter {
    struct Attachment: ~Copyable, ~Escapable {
        let storage: Interpreter.Storage

        var context: Context {
            Context(storage: storage)
        }

        @_lifetime(borrow storage)
        fileprivate init(_ storage: borrowing Interpreter.Storage) {
            self.storage = copy storage
        }
    }
}
