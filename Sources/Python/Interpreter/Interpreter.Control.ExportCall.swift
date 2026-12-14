//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - Interpreter.Control.ExportCall

extension Interpreter.Control {
    final class ExportCall: Sendable {
        typealias Reply = any Encodable & Sendable
        typealias Outcome = Interpreter.Control.Outcome<Reply>

        private let operation: @Sendable () async throws -> Reply
        private let context: Context
        private let executor: any TaskExecutor

        let pipe: Pipe
        private let state: Mutex<State>

        init(
            _ operation: @escaping @Sendable () async throws -> Reply,
            context: Context,
            executor: any TaskExecutor,
        ) throws {
            self.operation = operation
            self.context = context
            self.executor = executor

            self.pipe = try Pipe()
            self.state = .init(State(streams: context.streams))
        }

        func run(on owner: SerialOperations) async {
            await withTaskCancellationHandler(
                operation: { await runUntilCompletion(on: owner) },
                onCancel: cancel,
            )
        }

        private func runUntilCompletion(on owner: SerialOperations) async {
            await withDiscardingTaskGroup { group in
                group.addTask(executorPreference: executor) {
                    await self.invoke(on: owner)
                }

                // Python can cancel this await before the Swift operation returns.
                await waitForCompletion()
                group.cancelAll()
            }
        }

        private func waitForCompletion() async {
            await withCheckedContinuation { continuation in
                let finished = state.withLock { $0.waitForCompletion(continuation) }
                if finished {
                    continuation.resume()
                }
            }
        }

        private func invoke(on owner: SerialOperations) async {
            do {
                try Task.checkCancellation()
                guard state.withLock({ $0.begin() }) else {
                    return
                }

                let result = try await CurrentContext.withCallback(
                    on: owner,
                    export: context.invocation,
                    operation,
                )
                finish(.success(result))
            } catch {
                finish(.failure(error))
            }
        }

        // MARK: Callback access and completion

        func take() -> Outcome? {
            state.withLock { $0.take() }
        }

        func withContext<Result: ~Copyable>(
            _ body: (borrowing Context) throws -> Result,
        ) throws -> Result {
            try context.withAccess(body)
        }

        func checkActive() throws {
            guard state.withLock({ $0.phase.isPending }) else {
                throw Failure.closed
            }
        }

        func cancel() {
            finish(.failure(CancellationError()))
        }

        private func finish(_ outcome: Outcome) {
            guard let completion = state.withLock({ $0.finish(outcome) }) else {
                return
            }

            // A queued export can be cancelled without ever entering withCallback.
            if case .queued = completion.previous {
                context.invocation?.finish()
            }

            // Keep the stream descriptors alive until both waiters have been signalled.
            withExtendedLifetime(completion.streams) {
                pipe.signal()
                completion.waiter?.resume()
            }

            for method in completion.methods {
                method.cancel()
            }
        }
    }
}

// MARK: Interpreter.Control.ExportCall + Imported calls

extension Interpreter.Control.ExportCall {
    func submit(_ method: any ImportedCallRequest) throws {
        try state.withLock { state in
            guard state.phase.isPending else {
                throw CancellationError()
            }

            // Polling takes this lock too. A failed notification must leave the queue intact.
            try notify(&state)
            state.methods.append(method)
        }
    }

    func wake() {
        try? state.withLock { state in
            if state.phase.isPending {
                try notify(&state)
            }
        }
    }

    func poll() throws -> [any ImportedCallRequest]? {
        try state.withLock { state in
            if state.notified {
                try pipe.consumeNotification()
                state.notified = false
            }

            guard state.phase.isPending else {
                return nil
            }
            return exchange(&state.methods, with: [])
        }
    }

    private func notify(_ state: inout State) throws {
        if !state.notified {
            try pipe.notify()
            state.notified = true
        }
    }
}

// MARK: - Interpreter.Control.ExportCall.Phase

extension Interpreter.Control.ExportCall {
    private enum Phase {
        case queued
        case running
        case ready(Outcome)
        case taken

        var isPending: Bool {
            switch self {
            case .queued, .running:
                true
            case .ready, .taken:
                false
            }
        }
    }
}

// MARK: - Interpreter.Control.ExportCall.State

extension Interpreter.Control.ExportCall {
    private struct State {
        var phase: Phase = .queued
        var completion: CheckedContinuation<Void, Never>?

        var streams: Session.Stream.Descriptors?

        // A single notification covers all methods waiting for the next Python poll.
        var methods: [any ImportedCallRequest] = []
        var notified: Bool = false

        mutating func begin() -> Bool {
            guard case .queued = phase else {
                return false
            }
            phase = .running
            return true
        }

        mutating func waitForCompletion(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            guard phase.isPending else {
                return true
            }
            completion = continuation
            return false
        }

        mutating func take() -> Outcome? {
            guard case let .ready(outcome) = phase else {
                return nil
            }
            phase = .taken
            return outcome
        }

        mutating func finish(_ outcome: Outcome) -> (
            previous: Phase,
            methods: [any ImportedCallRequest],
            waiter: CheckedContinuation<Void, Never>?,
            streams: Session.Stream.Descriptors?,
        )? {
            guard phase.isPending else {
                return nil
            }

            return (
                exchange(&phase, with: .ready(outcome)),
                exchange(&methods, with: []),
                exchange(&completion, with: nil),
                exchange(&streams, with: nil),
            )
        }
    }
}

// MARK: - Interpreter.Control.CallID

extension Interpreter.Control {
    struct CallID: Hashable, Sendable {
        let rawValue: Int
    }
}
