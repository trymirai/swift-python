//
//  Created by Anton Spivak
//

import Synchronization

extension Context {
    final class Invocation: Sendable {
        private struct State {
            var active: Bool = true
            var operations: SerialOperations?

            // The callback already retains its context and this invocation.
            weak var callback: Interpreter.Control.ExportCall?
        }

        private let state: Mutex = .init(State())

        var operations: SerialOperations? {
            state.withLock { $0.operations }
        }

        var isActive: Bool {
            state.withLock { $0.active }
        }

        func enter(_ operations: SerialOperations) {
            state.withLock { $0.operations = operations }
        }

        func checkActive() throws {
            guard isActive else {
                throw Failure.closed
            }
        }

        func bind(_ callback: Interpreter.Control.ExportCall) {
            state.withLock { $0.callback = callback }
        }

        func callback() throws -> Interpreter.Control.ExportCall {
            try state.withLock { state in
                guard state.active, let callback = state.callback else {
                    throw Failure.closed
                }
                return callback
            }
        }

        // Tasks can outlive the callback whose task-local value they inherited.
        func finish() {
            state.withLock {
                $0.active = false
                $0.operations = nil
            }
        }
    }
}
