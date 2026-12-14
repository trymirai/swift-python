//
//  Created by Anton Spivak
//

import Synchronization

// MARK: - Interpreter.Control

extension Interpreter {
    final class Control: Sendable {
        typealias Outcome<Value> = Swift::Result<Value, any Swift::Error>

        let interruption: Interruption
        let subprocesses: Subprocesses

        let hasOutputHandler: Bool
        private let state: Mutex<State>

        init(
            interruption: Interruption,
            scope: any Sendable? = nil,
            output: Output.Handler? = nil,
        ) throws {
            self.interruption = interruption
            self.subprocesses = try Subprocesses()

            self.hasOutputHandler = output != nil
            self.state = .init(State(scope: scope, outputHandler: output))

            try interruption.attach(self)
        }

        var scope: any Sendable? {
            state.withLock { $0.scope }
        }
    }
}

// MARK: Interpreter.Control + Native access

extension Interpreter.Control {
    func checkAccess() throws {
        try interruption.check()
        try state.withLock { try $0.checkAccess() }
    }

    func withAccess<Result: ~Copyable>(_ body: () throws -> Result) throws -> Result {
        try interruption.check()
        try state.withLock { try $0.beginAccess() }
        defer {
            let completion = state.withLock { $0.endAccess() }
            completion?.resume()
        }
        return try body()
    }

    func finishAccesses() async {
        guard state.withLock({ $0.closeAccesses() }) else {
            return
        }

        // The last access can finish before we install the continuation.
        await withCheckedContinuation { continuation in
            let finished = state.withLock { $0.finishAccesses(continuation) }
            if finished {
                continuation.resume()
            }
        }
    }
}

// MARK: Interpreter.Control + Callback dispatch

extension Interpreter.Control {
    @concurrent
    func dispatch(owner: SerialOperations) async {
        var batch = await nextCalls()
        guard !batch.isEmpty else {
            return
        }
        await withDiscardingTaskGroup { group in
            repeat {
                for call in batch {
                    group.addTask { await call.run(on: owner) }
                }
                batch = await nextCalls()
            } while !batch.isEmpty
            group.cancelAll()
        }
    }

    private func nextCalls() async -> [ExportCall] {
        await withCheckedContinuation { continuation in
            if let batch = state.withLock({ $0.nextCalls(continuation) }) {
                continuation.resume(returning: batch)
            }
        }
    }

    func submit(_ call: ExportCall, id: CallID) throws {
        let waiter = try state.withLock { try $0.admit(call, id: id) }
        waiter?.resume(returning: [call])
    }

    func cancelExport(_ id: CallID) {
        state.withLock { $0.calls.removeValue(forKey: id) }?.cancel()
    }

    func export(_ id: CallID) throws -> ExportCall {
        guard let call = state.withLock({ $0.calls[id] }) else {
            throw Failure("Unknown Swift callback.")
        }
        return call
    }

    func takeExport(_ id: CallID) throws -> any Encodable & Sendable {
        let call = try export(id)
        guard let outcome = call.take() else {
            throw Failure("The Swift callback has not completed.")
        }
        defer { cancelExport(id) }
        return try outcome.get()
    }
}

// MARK: Interpreter.Control + Interruption and settlement

extension Interpreter.Control {
    // Allocate a wakeup only for operations that actually wait on a descriptor.
    func interruptionDescriptor() throws -> Int32 {
        try interruption.check()
        return try state.withLock { try $0.interruptionDescriptor() }
    }

    func interrupt() {
        subprocesses.stop()
        endCalls(interrupted: true)
    }

    func endCalls(interrupted: Bool = false) {
        let (waiter, calls, pipe) = state.withLock { $0.endCalls(interrupted: interrupted) }

        if interrupted {
            pipe?.signal()
        }
        waiter?.resume(returning: [])
        for call in calls.values {
            call.cancel()
        }
    }

    func close() {
        // A captured object may call back into the session from deinit.
        let (pipe, scope, output) = state.withLock { state in
            (
                exchange(&state.pipe, with: nil),
                exchange(&state.scope, with: nil),
                exchange(&state.outputHandler, with: nil),
            )
        }
        pipe?.close()
        withExtendedLifetime((scope, output)) {}
    }

    func write(_ stream: Output.Stream, _ text: String) {
        let outputHandler = state.withLock { $0.outputHandler }
        outputHandler?(stream, text)
    }
}

// MARK: - Interpreter.Control.State

private extension Interpreter.Control {
    typealias CallWaiter = CheckedContinuation<[ExportCall], Never>

    struct State {
        private var accepting = true
        var pipe: Pipe?

        private var waiter: CallWaiter?
        private var pending: [CallID] = []
        var calls: [CallID: ExportCall] = [:]

        private var activeAccesses: Int = 0
        private var accessesClosed: Bool = false
        private var accessCompletion: CheckedContinuation<Void, Never>?

        var scope: any Sendable?
        var outputHandler: Output.Handler?

        init(scope: any Sendable?, outputHandler: Output.Handler?) {
            self.scope = scope
            self.outputHandler = outputHandler
        }

        mutating func interruptionDescriptor() throws -> Int32 {
            guard accepting else {
                throw Failure.closed
            }
            let pipe = try pipe ?? Pipe()
            self.pipe = pipe
            return try pipe.readDescriptor().rawValue
        }

        // MARK: Native access

        func checkAccess() throws {
            guard accepting, !accessesClosed else {
                throw Failure.closed
            }
        }

        mutating func beginAccess() throws {
            try checkAccess()
            activeAccesses += 1
        }

        mutating func endAccess() -> CheckedContinuation<Void, Never>? {
            activeAccesses -= 1
            return activeAccesses == 0 ? exchange(&accessCompletion, with: nil) : nil
        }

        mutating func closeAccesses() -> Bool {
            accessesClosed = true
            return activeAccesses != 0
        }

        mutating func finishAccesses(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            guard activeAccesses != 0 else {
                return true
            }
            accessCompletion = continuation
            return false
        }

        // MARK: Callback queue

        // There is one dispatcher. Submissions that arrive while it is busy
        // form the next batch. An empty batch ends dispatch.
        mutating func nextCalls(_ continuation: CallWaiter) -> [ExportCall]? {
            guard accepting else {
                return []
            }

            if let batch = takePendingCalls() {
                return batch
            }

            waiter = continuation
            return nil
        }

        private mutating func takePendingCalls() -> [ExportCall]? {
            guard !pending.isEmpty else {
                return nil
            }

            // A cancelled await may have removed the last call in the batch.
            let batch = pending.compactMap { calls[$0] }
            pending.removeAll(keepingCapacity: true)
            return batch.isEmpty ? nil : batch
        }

        mutating func endCalls(interrupted: Bool) -> (CallWaiter?, [CallID: ExportCall], Pipe?) {
            accepting = false

            // asyncio may poll a cancelled export before its coroutine unwinds.
            // Keep those tickets valid until the final drain.
            let outstanding = interrupted ? calls : exchange(&calls, with: [:])
            return (exchange(&waiter, with: nil), outstanding, pipe)
        }

        mutating func admit(_ call: ExportCall, id: CallID) throws -> CallWaiter? {
            guard accepting else {
                throw CancellationError()
            }

            calls[id] = call
            if let waiter = exchange(&waiter, with: nil) {
                return waiter
            }
            pending.append(id)
            return nil
        }
    }
}
