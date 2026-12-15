//
//  Created by Anton Spivak
//

internal import libcpython
internal import SystemPackage

extension Session.Operation.ExportCall {
    @_lifetime(borrow attachment)
    func poll(
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        guard let methods = try poll() else {
            return try Object(encoding: Value.none, in: attachment)
        }

        do {
            return try makeRequests(for: methods, in: attachment)
        } catch {
            for method in methods {
                method.cancel()
            }
            throw error
        }
    }

    @_lifetime(borrow attachment)
    private func makeRequests(
        for methods: [any ImportedCallRequest],
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        let list = unsafe try Object.take(PyList_New(methods.count), in: attachment)
        for (index, method) in methods.enumerated() {
            let function = try Object.makeFunction(method, in: attachment)
            unsafe try Object.setListItem(
                function,
                at: index,
                in: list.pointer,
                failure: "Unable to deliver an imported Python method.",
            )
        }
        return list
    }

    @_lifetime(borrow attachment)
    static func start(
        _ operation: @escaping ModuleDefinition.Function.AsyncOperation,
        during invocation: Context.Invocation,
        scope: Interpreter.Scope,
        execution: Session.Operation,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        let storage = attachment.storage
        let call = try Self(
            operation,
            context: attachment.context,
            executor: scope.executorForCallbacks(),
        )
        invocation.bind(call)

        let id = storage.operationContext.allocateCallID()
        let ticket = try Object(
            encoding: [Int(call.pipe.readDescriptor().rawValue), id.rawValue],
            in: attachment,
        )

        try execution.submit(call, id: id)
        return ticket
    }
}
