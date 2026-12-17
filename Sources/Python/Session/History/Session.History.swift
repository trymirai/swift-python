//
//  Created by Anton Spivak
//

import Synchronization
public import SystemPackage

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

// MARK: - Session.History.Entry

public extension Session.History {
    /// Where to record one interactive input and which history number to use.
    struct Entry: Sendable {
        /// Omit to assign a number when the block reaches the front of the queue.
        public let reservation: Session.Reservation?

        /// A new file at an absolute path in an existing directory. Omit to keep the source
        /// in memory. Eviction removes the file. Closing the session keeps it.
        public let path: FilePath?

        public init(reservation: Session.Reservation? = nil, path: FilePath? = nil) {
            self.reservation = reservation
            self.path = path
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
        private let path: FilePath?

        let reservedNumber: Int?

        init?(source: Interpreter.Source, entry: Entry?, store: Store?) throws {
            guard let entry, case let .interactive(source) = source else {
                return nil
            }
            guard let store else {
                if entry.reservation != nil || entry.path != nil {
                    throw Failure("A reservation or input file requires session history.")
                }
                return nil
            }

            self.store = store
            self.source = source
            self.path = entry.path
            self.reservedNumber = try entry.reservation?.claim(in: store)
        }

        func record(number: inout Int?) async throws {
            let destination = try path.map(Runtime.Path.init)
            let next = try number ?? store.reserveNumber()

            // Even an interrupted write must report its assigned number.
            number = next
            try await store.save(source, number: next, destination: destination)
        }
    }
}
