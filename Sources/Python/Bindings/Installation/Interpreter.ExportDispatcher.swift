//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Interpreter.ExportDispatcher

extension Interpreter {
    // Owned by the interpreter's callback capsule. Only owned values enter Swift tasks.
    final class ExportDispatcher {
        private let functions: [ExportPlan.Entry]

        init(_ functions: [ExportPlan.Entry]) {
            self.functions = functions
        }
    }
}

// MARK: - Interpreter.ExportDispatcher + Object.Callable

extension Interpreter.ExportDispatcher: Object.Callable {
    @_lifetime(borrow attachment)
    func call(
        _ request: borrowing Object,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        let command = try Command(request)
        let storage = attachment.storage

        func freezeType() throws {
            let type = try request.tupleItem(at: 1)
            try Object.check(
                unsafe CPython_FreezeType(type.pointer),
                "Unable to freeze a Python class.",
            )
        }

        func registerWrapper() throws {
            try storage.requireClassRegistry().registerWrapperFactory(
                request.tupleItem(at: 1),
                in: storage,
            )
        }

        func registerType() throws {
            let key = try request.tupleItem(at: 1).string()
            let type = try request.tupleItem(at: 2)
            try storage.requireClassRegistry().register(type, forKey: key, in: storage)
        }

        func callID() throws -> Session.Operation.CallID {
            .init(rawValue: try request.tupleItem(at: 1).decode())
        }

        switch command {
        case .freeze:
            try freezeType()
        case .registerType:
            try registerType()
        case .registerWrapper:
            try registerWrapper()
        case .bind:
            try storage.requireClassRegistry().bind(request.tupleItem(at: 1))
        case .call, .start:
            return try invokeExport(command, request: request, in: attachment)
        case .poll:
            let callback = try activeExecution().operation.export(callID())
            return try callback.poll(in: attachment)
        case .take:
            let id = try callID()
            let result = try activeExecution().operation.takeExport(id)
            return try Object(encoding: result, in: attachment)
        case .cancel:
            let id = try callID()
            Interpreter.Scope.current?.execution?.cancelExport(id)
        }

        return try Object(encoding: Value.none, in: attachment)
    }

    @_lifetime(borrow attachment)
    private func invokeExport(
        _ command: Command,
        request: borrowing Object,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        let id: Int = try request.tupleItem(at: 1).decode()
        guard functions.indices.contains(id) else {
            throw Failure(.typeError, message: "Unknown Swift callback.")
        }
        let arguments = try request.tupleItem(at: 2)
        let match = try functions[id].select(
            arguments,
            marker: attachment.storage.defaultArgumentMarker,
        )
        if let index = match.argumentIndex {
            return try invoke(command, match.body, arguments.tupleItem(at: index), in: attachment)
        }
        return try invoke(command, match.body, arguments, in: attachment)
    }

    @_lifetime(borrow attachment)
    private func invoke(
        _ command: Command,
        _ body: ModuleDefinition.Function.Body,
        _ arguments: borrowing Object,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        let (scope, execution) = try activeExecution()

        let invocation = Context.Invocation()
        let previous = exchange(&scope.invocation, with: invocation)
        defer { scope.invocation = previous }

        // Only the asynchronous path transfers ownership of the invocation to a queued call.
        switch (command, body) {
        case let (.call, .synchronous(invoke)):
            defer { invocation.finish() }
            var encoder = Encoder(in: attachment)
            try CurrentContext.withoutExport { try invoke(arguments, &encoder) }
            return unsafe try Object(owned: encoder.take(), in: attachment)

        case let (.start, .asynchronous(prepare)):
            do {
                let operation = try CurrentContext.withoutExport { try prepare(arguments) }
                return try Session.Operation.ExportCall.start(
                    operation,
                    during: invocation,
                    scope: scope,
                    execution: execution,
                    in: attachment,
                )
            } catch {
                invocation.finish()
                throw error
            }

        default:
            throw Failure("Invalid Swift callback mode.")
        }
    }

    private func activeExecution() throws
        -> (scope: Interpreter.Scope, operation: Session.Operation)
    {
        guard let scope = Interpreter.Scope.current, let execution = scope.execution else {
            throw Failure("Swift callbacks require an active Python execution.")
        }
        return (scope, execution)
    }
}

// MARK: - Interpreter.ExportDispatcher.Command

private extension Interpreter.ExportDispatcher {
    enum Command: String {
        case freeze
        case registerType = "register_type"
        case registerWrapper = "register_wrap"
        case bind

        case call
        case start

        case poll
        case take
        case cancel

        init(_ request: borrowing Object) throws {
            let name = try request.tupleItem(at: 0).string()
            guard let command = Self(rawValue: name) else {
                throw Failure(.valueError, message: "Unknown Swift callback command.")
            }
            self = command
        }
    }
}
