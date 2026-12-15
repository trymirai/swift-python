//
//  Created by Anton Spivak
//

extension ImportedCall {
    func value(during callback: Session.Operation.ExportCall) async throws -> Result {
        try await Delivery(self).value(during: callback)
    }

    // An active export must reuse its Python loop. Enqueuing on its session would deadlock.
    func valueOnOwner() async throws -> Result {
        if let callback = try CurrentContext.activeExport() {
            return try await value(during: callback)
        }
        guard let owner = receiver.generation?.session else {
            throw Failure.closed
        }
        return try await value(in: owner)
    }

    func value(
        in session: Session?,
        from parent: Context? = nil,
        scope: any Sendable? = nil,
    ) async throws -> Result {
        try Task.checkCancellation()
        guard let session else {
            return try await value(during: CurrentContext.callback())
        }

        return try await session.withAttachment(
            generation: receiver.generation,
            in: parent,
            scope: scope,
        ) { try run(in: $0) }
    }

    private func run(in attachment: borrowing Interpreter.Attachment) throws -> Result {
        guard let execution = Interpreter.Scope.current?.execution else {
            throw Failure.closed
        }

        let delivery = Delivery(self)
        let request = try Object.makeFunction(delivery, in: attachment)
        let module = try Object.import(
            module: "_swift_python_runtime.async_support",
            in: attachment,
        )

        let control = try execution.makeCallback(
            streamsOutput: execution.hasOutputHandler,
            in: attachment,
        )

        let run = try module(methodNamed: "run_imported")
        let awaitResult = try Object(encoding: awaitsResult, in: attachment)

        do {
            _ = unsafe try run.callInterruptibly(
                [request.pointer, control.pointer, awaitResult.pointer],
            )
        } catch {
            // The driver can exit before Python sends the terminal callback.
            delivery.discard()
            throw error
        }

        return try delivery.takeResult()
    }
}
