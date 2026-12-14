//
//  Created by Anton Spivak
//

internal import NIOCore
import Synchronization

// MARK: - SerialOperations

// Admission is independent of the executor. The interpreter thread can be
// blocked waiting for a Swift callback while that callback tries to enter.
final class SerialOperations: Sendable {
    private let state: Mutex<State> = .init(State())

    func withReservation<Result>(
        canWait: @autoclosure () -> Bool = true,
        _ body: () async throws -> Result,
    ) async throws -> Result {
        try Task.checkCancellation()

        let admitted = try state.withLock { try $0.reserveOperation() }
        if !admitted {
            guard canWait() else {
                throw Failure.busy
            }
            try await waitForTurn()
        }

        defer { await release() }
        try Task.checkCancellation()
        return try await body()
    }

    func drain(
        wait: Bool,
        _ body: @escaping @Sendable () async -> Void,
    ) async {
        if wait {
            await waitToClose()
        } else if !state.withLock({ $0.beginCleanup(body) }) {
            return
        }

        await body()
        await release()
    }

    // MARK: Waiting for admission

    private func waitToClose() async {
        await withCheckedContinuation { continuation in
            let admitted = state.withLock { $0.beginClose(continuation) }
            if admitted {
                continuation.resume()
            }
        }
    }

    private func waitForTurn() async throws {
        let ticket = Ticket()

        try await withTaskCancellationHandler(
            operation: {
                try await enqueue(ticket)
            },
            onCancel: {
                let continuation = state.withLock { $0.removeOperation(ticket) }
                continuation?.resume(throwing: CancellationError())
            },
        )
    }

    private func enqueue(_ ticket: Ticket) async throws {
        try await withCheckedThrowingContinuation { continuation in
            let result = state.withLock { $0.enqueue(ticket, continuation) }
            if let result {
                continuation.resume(with: result)
            }
        }
    }

    // A resumed waiter takes over the reservation. Deferred cleanup runs here instead.
    private func release() async {
        while let waiter = state.withLock({ $0.advance() }) {
            switch waiter {
            case let .cleanup(body):
                await body()
            case let .operation(_, continuation):
                continuation.resume()
                return
            case let .closing(continuation):
                continuation.resume()
                return
            }
        }
    }
}

// MARK: SerialOperations.Ticket

private extension SerialOperations {
    final class Ticket: Sendable {}
}

// MARK: - SerialOperations.Waiter

private extension SerialOperations {
    typealias OperationContinuation = CheckedContinuation<Void, any Swift::Error>

    enum Waiter {
        case operation(Ticket, OperationContinuation)
        case closing(CheckedContinuation<Void, Never>)
        case cleanup(@Sendable () async -> Void)

        var ticket: Ticket? {
            if case let .operation(ticket, _) = self {
                ticket
            } else {
                nil
            }
        }
    }
}

// MARK: SerialOperations.State

private extension SerialOperations {
    struct State {
        private var closing = false

        private var busy = false
        private var queue: CircularBuffer<Waiter> = .init(initialCapacity: 2)

        mutating func reserveOperation() throws -> Bool {
            guard !closing else {
                throw Failure.closed
            }
            return reserve()
        }

        // Every external close waits its turn. A callback only schedules cleanup once.
        mutating func beginClose(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            closing = true
            return reserveOrEnqueue(.closing(continuation))
        }

        mutating func beginCleanup(_ body: @escaping @Sendable () async -> Void) -> Bool {
            guard !closing else {
                return false
            }
            closing = true
            return reserveOrEnqueue(.cleanup(body))
        }

        mutating func enqueue(
            _ ticket: Ticket,
            _ continuation: OperationContinuation,
        ) -> Swift::Result<Void, any Swift::Error>? {
            // Cancellation or close may have won the race since the first reservation attempt.
            if Task.isCancelled {
                return .failure(CancellationError())
            }
            if closing {
                return .failure(Failure.closed)
            }
            return reserveOrEnqueue(.operation(ticket, continuation)) ? .success(()) : nil
        }

        mutating func removeOperation(_ ticket: Ticket) -> OperationContinuation? {
            guard
                let index = queue.firstIndex(where: { $0.ticket === ticket }),
                case let .operation(_, continuation) = queue.remove(at: index)
            else {
                return nil
            }
            return continuation
        }

        private mutating func reserve() -> Bool {
            guard !busy else {
                return false
            }
            busy = true
            return true
        }

        // True transfers the reservation now. A queued waiter resumes from release().
        private mutating func reserveOrEnqueue(_ waiter: Waiter) -> Bool {
            if reserve() {
                return true
            }
            queue.append(waiter)
            return false
        }

        mutating func advance() -> Waiter? {
            let next = queue.popFirst()
            busy = next != nil
            return next
        }
    }
}
