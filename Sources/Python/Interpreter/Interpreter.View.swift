//
//  Created by Anton Spivak
//

internal import libcpython

extension Interpreter {
    // CPython views may cross threads and remain valid after their interpreter closes.
    @safe
    final class View: @unchecked Sendable {
        private let pointer: OpaquePointer

        // Set before publication. A surviving reference must not keep its interpreter alive.
        private weak var storage: Storage?

        static func makeStorage(
            session: Session?,
            schedule: @escaping @Sendable () -> Void,
        ) throws -> Storage {
            let view = try View()
            let storage = Storage(
                key: CPython_InterpreterKey(),
                view: view,
                session: session,
                schedule: schedule,
            )
            view.storage = storage
            return storage
        }

        private init() throws {
            guard let pointer = unsafe PyInterpreterView_FromCurrent() else {
                throw Failure("Unable to retain the Python interpreter view.")
            }
            unsafe self.pointer = pointer
        }

        deinit {
            unsafe PyInterpreterView_Close(pointer)
        }

        @unsafe
        func withStorage<Result: ~Copyable>(
            _ body: (Storage, OpaquePointer) throws -> Result,
        ) throws -> Result {
            guard let guardPointer = unsafe PyInterpreterGuard_FromView(pointer) else {
                throw Reference.wrongInterpreter()
            }
            defer { unsafe PyInterpreterGuard_Close(guardPointer) }

            guard let storage else {
                throw Failure.closed
            }
            return unsafe try body(storage, guardPointer)
        }
    }
}
