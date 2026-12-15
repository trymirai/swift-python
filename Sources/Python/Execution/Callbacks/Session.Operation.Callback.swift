//
//  Created by Anton Spivak
//

extension Session.Operation {
    @_lifetime(borrow attachment)
    func makeCallback(
        streamsOutput: Bool,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Object {
        try Object.makeFunction(
            Callback(execution: self, streamsOutput: streamsOutput),
            in: attachment,
        )
    }

    private struct Callback: Object.Callable {
        let execution: Session.Operation
        let streamsOutput: Bool

        @_lifetime(borrow attachment)
        func call(
            _ arguments: borrowing Object,
            in attachment: borrowing Interpreter.Attachment,
        ) throws -> Object {
            switch try arguments.tupleItem(at: 0).string() {
            case "descriptor":
                return try Object(
                    encoding: execution.interruptionDescriptor(),
                    in: attachment,
                )

            case "interrupted":
                // A cancelled child may wake asyncio before the parent's handler sets the flag.
                let interrupted = Task.isCancelled || execution.interruption.isInterrupted
                return try Object(encoding: interrupted, in: attachment)

            case "capture":
                return try Object(encoding: streamsOutput, in: attachment)

            case "write":
                try write(arguments)
                return try Object(encoding: Value.none, in: attachment)

            default:
                throw Failure(.valueError, message: "Unknown Swift execution command.")
            }
        }

        private func write(_ arguments: borrowing Object) throws {
            guard streamsOutput else {
                return
            }

            let name = try arguments.tupleItem(at: 1).string()
            guard let stream = Output.Stream(rawValue: name) else {
                throw Failure(
                    .valueError,
                    message: "Unknown Python output stream: \(name).",
                )
            }
            try execution.write(stream, arguments.tupleItem(at: 2).string())
        }
    }
}
