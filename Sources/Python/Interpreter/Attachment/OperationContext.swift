//
//  Created by Anton Spivak
//

internal import libcpython

@safe
final class OperationContext {
    // Ticket IDs must remain unique across operations using the same event loop.
    private var nextCallID = 0

    func allocateCallID() -> Session.Operation.CallID {
        let id = nextCallID
        nextCallID += 1
        return .init(rawValue: id)
    }

    // The outer attachment owns the marker. Reentrant callbacks borrow it under the GIL.
    private weak var currentOperation: Session.Operation?
    private var operationMarker: UnsafeMutablePointer<PyObject>?

    func withValue<Result: ~Copyable>(
        _ execution: Session.Operation,
        forCallback: Bool,
        _ body: () throws -> Result,
    ) throws -> Result {
        if forCallback, currentOperation !== execution {
            throw Failure.closed
        }

        var context = unsafe CPython_OperationContext()
        return try withUnsafeMutablePointer(to: &context) { pointer in
            try Object.check(
                unsafe CPython_EnterOperationContext(
                    pointer,
                    forCallback ? operationMarker : nil,
                ),
                "Unable to enter the Python operation context.",
            )
            defer { unsafe CPython_LeaveOperationContext(pointer) }

            guard !forCallback else {
                return try body()
            }

            return unsafe try withActiveMarker(pointer.pointee.marker, for: execution, body)
        }
    }

    @unsafe
    private func withActiveMarker<Result: ~Copyable>(
        _ marker: UnsafeMutablePointer<PyObject>?,
        for execution: Session.Operation,
        _ body: () throws -> Result,
    ) rethrows -> Result {
        currentOperation = execution
        unsafe operationMarker = marker
        defer {
            unsafe operationMarker = nil
            currentOperation = nil
        }
        return try body()
    }
}
