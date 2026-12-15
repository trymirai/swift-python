//
//  Created by Anton Spivak
//

internal import libcpython
import Synchronization

// MARK: - Interruption

// Cancellation and publication race for the same transition out of .running.
// Once sealed, the caller can publish without a late cancellation undoing the result.
final class Interruption: Sendable {
    private let state: Mutex<State> = .init(State())

    var isInterrupted: Bool {
        state.withLock { $0.phase == .interrupted }
    }

    func check() throws {
        if isInterrupted {
            throw CancellationError()
        }
    }

    func run<Result>(
        onInterruption: ((Swift::Result<Result, any Swift.Error>) -> Result)? = nil,
        _ operation: (Interruption) async throws -> Result,
    ) async throws -> Result {
        try await withTaskCancellationHandler(
            operation: {
                let result = await outcome { try await operation(self) }
                guard finish() else {
                    return try result.get()
                }
                guard let onInterruption else {
                    throw CancellationError()
                }
                return onInterruption(result)
            },
            onCancel: request,
        )
    }

    // Preserve both success and failure until callbacks and subprocesses have settled.
    func outcome<Value>(
        _ operation: () async throws -> Value,
    ) async -> Swift::Result<Value, any Swift.Error> {
        do {
            try check()
            return .success(try await operation())
        } catch {
            return .failure(error)
        }
    }

    func request() {
        // Notify outside the lock. Cancelling callbacks may reenter the operation.
        let operation = state.withLock { $0.interrupt() }
        operation?.interrupt()
    }

    @discardableResult
    func finish() -> Bool {
        state.withLock { $0.finish() }
    }

    // Only Python executions need an operation. Package work uses cancellation checks directly.
    func attach(_ operation: Session.Operation) throws {
        try state.withLock { state in
            try state.requireRunning()
            state.operation = operation
        }
    }
}

// MARK: Interruption + Publication

extension Interruption {
    // Copies of a Commit expire together when the host callback returns.
    func withPublication(_ body: () async throws -> Void) async throws {
        try state.withLock { state in
            try state.requireRunning()
            state.publishing = true
        }
        defer { state.withLock { $0.publishing = false } }
        try await body()
    }

    func sealPublication() throws {
        try state.withLock { state in
            guard state.publishing else {
                throw Failure.closed
            }
            if state.finish() {
                throw CancellationError()
            }
        }
    }

    func seal() throws {
        if finish() {
            throw CancellationError()
        }
    }
}

// MARK: Interruption.State

private extension Interruption {
    struct State {
        enum Phase {
            case running
            case interrupted
            case finished
        }

        var phase: Phase = .running
        var publishing: Bool = false

        weak var operation: Session.Operation?
        var evaluations: Evaluations = .init()

        func requireRunning() throws {
            guard phase == .running else {
                throw CancellationError()
            }
        }

        // Sealing twice is harmless. Cancellation wins only while the operation is running.
        mutating func finish() -> Bool {
            if phase == .running {
                phase = .finished
            }
            return phase == .interrupted
        }

        mutating func interrupt() -> Session.Operation? {
            guard phase == .running else {
                return nil
            }

            phase = .interrupted
            evaluations.requestInterrupt()
            return operation
        }

        mutating func beginEvaluation(in interpreter: UInt, on thread: UInt) {
            evaluations.begin(in: interpreter, on: thread)
            if phase == .interrupted {
                evaluations.requestInterrupt()
            }
        }

        mutating func endEvaluation(on thread: UInt) {
            evaluations.end(on: thread, interrupted: phase == .interrupted)
        }
    }
}

// MARK: Interruption + Python thread states

extension Interruption {
    func withEvaluation<Result: ~Copyable>(
        in interpreter: UInt,
        _ body: () throws -> Result,
    ) rethrows -> Result {
        let thread = unsafe UInt(bitPattern: PyThreadState_Get())
        state.withLock { $0.beginEvaluation(in: interpreter, on: thread) }
        defer { state.withLock { $0.endEvaluation(on: thread) } }

        var evaluation = unsafe makeEvaluation()
        return try withUnsafeMutablePointer(to: &evaluation) { pointer in
            let previous = unsafe CPython_SetEvaluation(pointer)
            defer { _ = unsafe CPython_SetEvaluation(previous) }
            return try body()
        }
    }

    // CPython borrows this callback until the previous evaluation is restored.
    private func makeEvaluation() -> CPython_Evaluation {
        unsafe CPython_Evaluation(
            context: Unmanaged.passUnretained(self).toOpaque(),
            interrupt: { context in
                guard let context = unsafe context else {
                    return false
                }
                let owner = unsafe Unmanaged<Interruption>.fromOpaque(context).takeUnretainedValue()
                return owner.deliver()
            },
        )
    }

    private func deliver() -> Bool {
        let current = unsafe UInt(bitPattern: PyThreadState_Get())
        return state.withLock { state in
            state.phase == .interrupted && state.evaluations.markInterrupted(on: current)
        }
    }
}

// MARK: Interruption.Evaluations

private extension Interruption {
    struct Evaluations {
        private struct Thread {
            var depth: Int = 0
            var interrupted: Bool = false
        }

        private var interpreter: UInt?
        private var threads: [UInt: Thread] = [:]

        mutating func begin(in interpreter: UInt, on thread: UInt) {
            precondition(self.interpreter == nil || self.interpreter == interpreter)
            self.interpreter = interpreter
            threads[thread, default: .init()].depth += 1
        }

        mutating func end(on thread: UInt, interrupted: Bool) {
            guard var current = threads[thread] else {
                preconditionFailure("Unbalanced Python evaluation.")
            }
            current.depth -= 1
            if current.depth == 0 {
                threads.removeValue(forKey: thread)
            } else {
                threads[thread] = current
            }

            if threads.isEmpty {
                interpreter = nil
            } else if interrupted {
                requestInterrupt()
            }
        }

        func requestInterrupt() {
            // The state lock prevents the final evaluation from clearing the interpreter here.
            if let interpreter, let pointer = unsafe OpaquePointer(bitPattern: interpreter) {
                unsafe CPython_RequestEvaluationInterrupt(pointer)
            }
        }

        mutating func markInterrupted(on thread: UInt) -> Bool {
            let shouldDeliver = threads[thread]?.interrupted == false
            if shouldDeliver {
                threads[thread]?.interrupted = true
            }

            // Each attachment delivers on its own thread so its loop can unwind safely.
            if threads.values.contains(where: { !$0.interrupted }) {
                requestInterrupt()
            }
            return shouldDeliver
        }
    }
}
