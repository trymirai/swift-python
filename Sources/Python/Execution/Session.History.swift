//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - Session.Reservation

public extension Session {
    /// A single-use history number for an interactive evaluation in this session.
    final class Reservation: Sendable {
        public let number: Int

        private let history: History.Store
        private let isConsumed: Mutex<Bool> = .init(false)

        init(in history: History.Store?) throws {
            guard let history else {
                throw Failure("Execution reservations require session history.")
            }
            self.number = try history.reserveNumber()
            self.history = history
        }

        func claim(in history: History.Store) throws -> Int {
            guard self.history === history else {
                throw Failure("The reservation belongs to another Python session.")
            }

            return try isConsumed.withLock { consumed in
                guard !consumed else {
                    throw Failure("The execution reservation has already been used.")
                }
                consumed = true
                return number
            }
        }
    }

    /// Reserves a history number without running Python or waiting for the operation queue.
    /// Requires history. Unused numbers remain gaps. Reset preserves the counter
    /// and outstanding reservations.
    nonisolated func reserve() throws -> Reservation {
        try Reservation(in: history)
    }
}

// MARK: - Session.History

public extension Session {
    /// Input sources and Python results retained by an interactive session.
    struct History: Sendable {
        /// A redirected source file is removed when its last history entry expires.
        public let inputs: Retention
        public let outputs: Retention

        public init(
            inputs: Retention = .unlimited,
            outputs: Retention = .unlimited,
        ) {
            self.inputs = inputs
            self.outputs = outputs
        }
    }
}

// MARK: - Session.History.Retention

public extension Session.History {
    /// Counts entries regardless of the size of each Python object.
    enum Retention: Sendable {
        /// Retains the last n entries. The count must be positive.
        case last(Int)
        case unlimited

        var limit: Int {
            switch self {
            case let .last(count):
                count
            case .unlimited:
                -1
            }
        }

        func validate() throws {
            if case let .last(count) = self, count <= 0 {
                throw Failure("A history entry limit must be positive.")
            }
        }
    }
}

// MARK: - Session.History.Request

extension Session.History {
    // Explicit reservations are consumed on submission. Automatic numbers are
    // assigned only after queue admission, in execution order.
    struct Request: Sendable {
        private let store: Store
        private let source: String

        let reservedNumber: Int?

        init?(
            source: Interpreter.Source,
            enabled: Bool,
            reservation: Session.Reservation?,
            history: Store?,
        ) throws {
            guard enabled, case let .interactive(source) = source, let history else {
                if reservation != nil {
                    throw Failure("A reservation requires recorded interactive input.")
                }
                return nil
            }

            self.store = history
            self.source = source
            self.reservedNumber = try reservation?.claim(in: history)
        }

        func record(
            redirecting redirects: [Session.Stream: Runtime.Path],
            number: inout Int?,
        ) async throws {
            let destination = try sourceDestination(in: redirects)
            let next = try number ?? store.reserveNumber()

            // Even an interrupted write must report its assigned number.
            number = next
            try await store.save(source, number: next, destination: destination)
        }

        private func sourceDestination(
            in redirects: [Session.Stream: Runtime.Path],
        ) throws -> Runtime.Path? {
            guard let destination = redirects[.source] else {
                return nil
            }

            let sourcePath = destination.file.lexicallyNormalized()
            let hasConflictingRedirect = redirects.contains { stream, path in
                stream != .source && path.file.lexicallyNormalized() == sourcePath
            }
            guard !hasConflictingRedirect else {
                throw Failure("A source history file must be separate from standard streams.")
            }
            return destination
        }
    }
}
