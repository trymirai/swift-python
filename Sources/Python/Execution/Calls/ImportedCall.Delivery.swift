//
//  Created by Anton Spivak
//

internal import libcpython
import Synchronization

// MARK: - ImportedCallRequest

protocol ImportedCallRequest: Object.Callable, Sendable {
    func cancel()
}

// MARK: - ImportedCall.Delivery

extension ImportedCall {
    final class Delivery: Sendable {
        private typealias Outcome = Swift::Result<Result, any Swift::Error>
        private typealias Continuation = CheckedContinuation<Void, Never>

        private let call: ImportedCall
        private let state: Mutex<State> = .init(.pending(nil))

        init(_ call: ImportedCall) {
            self.call = call
        }

        func discard() {
            // Release a decoded result after unlocking even if the driver failed.
            let outcome = state.withLock { $0.take() }
            withExtendedLifetime(outcome) {}
        }

        func value(during callback: Session.Operation.ExportCall) async throws -> Result {
            await withTaskCancellationHandler(
                operation: {
                    await withCheckedContinuation { continuation in
                        submit(continuation, to: callback)
                    }
                },
                onCancel: {
                    self.cancel()
                    callback.wake()
                },
            )
            return try takeResult()
        }

        private func submit(
            _ continuation: Continuation,
            to callback: Session.Operation.ExportCall,
        ) {
            guard state.withLock({ $0.install(continuation) }) else {
                continuation.resume()
                return
            }

            do {
                try callback.submit(self)
            } catch {
                finish(.failure(error))
            }
        }

        func takeResult() throws -> Result {
            guard let outcome = state.withLock({ $0.take() }) else {
                throw Failure("The Python call finished without a result.")
            }
            return try outcome.get()
        }

        private func finish(_ outcome: Outcome) {
            let continuation = state.withLock { $0.finish(outcome) }
            continuation?.resume()
        }
    }
}

// MARK: - ImportedCall.Delivery.State

extension ImportedCall.Delivery {
    private enum State {
        // Only a call inside an active export needs a separate Swift waiter.
        case pending(Continuation?)
        case finished(Outcome?)

        var isPending: Bool {
            if case .pending = self {
                true
            } else {
                false
            }
        }

        mutating func install(_ continuation: Continuation) -> Bool {
            guard case .pending(nil) = self else {
                return false
            }
            self = .pending(continuation)
            return true
        }

        mutating func finish(_ outcome: Outcome) -> Continuation? {
            guard case let .pending(continuation) = self else {
                return nil
            }
            self = .finished(outcome)
            return continuation
        }

        mutating func take() -> Outcome? {
            guard case let .finished(outcome) = exchange(&self, with: .finished(nil)) else {
                return nil
            }
            return outcome
        }
    }
}

// MARK: - ImportedCall.Delivery + ImportedCallRequest

extension ImportedCall.Delivery: ImportedCallRequest {
    func cancel() {
        finish(.failure(CancellationError()))
    }

    @_lifetime(borrow attachment)
    func call(
        _ request: borrowing Object,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        switch try request.tupleItem(at: 0).string() {
        case "pending":
            let pending = state.withLock { $0.isPending }
            return try Object(encoding: pending, in: attachment)
        case "call":
            return try invoke(in: attachment)
        case "return":
            finish(Swift::Result { try call.decode(request.tupleItem(at: 1)) })
        case "raise":
            try finish(raising: request.tupleItem(at: 1))
        case "cancel":
            cancel()
        default:
            throw Failure("Unknown imported method callback command.")
        }

        return try Object(encoding: Value.none, in: attachment)
    }

    @_lifetime(borrow attachment)
    private func invoke(in attachment: borrowing Interpreter.Attachment) throws -> Object {
        do {
            guard state.withLock({ $0.isPending }) else {
                throw CancellationError()
            }
            return try call.invoke(in: attachment)
        } catch {
            // Re-raising a Swift error in Python can only reconstruct built-in exceptions.
            finish(.failure(error))
            throw error
        }
    }

    private func finish(raising error: borrowing Object) throws {
        let type = unsafe try Object.take(PyObject_Type(error.pointer), in: error)
        unsafe PyErr_SetObject(type.pointer, error.pointer)

        finish(.failure(Object.failure("An imported Python method failed.")))
    }
}
