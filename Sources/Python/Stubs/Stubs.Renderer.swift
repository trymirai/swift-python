//
//  Created by Anton Spivak
//

// MARK: - Stubs.Renderer

extension Stubs {
    // CPython needs the same stack space here as it does in a session.
    actor Renderer {
        private nonisolated let executor: Interpreter.Executor

        nonisolated var unownedExecutor: UnownedSerialExecutor {
            unsafe executor.asUnownedSerialExecutor()
        }

        init() throws {
            executor = try Interpreter.Executor()
        }

        deinit { executor.finish() }

        func render(_ schema: [ExportSchema]) throws -> [String: String] {
            try Task.checkCancellation()
            let interpreter = try Interpreter()

            return try interpreter.withAttached { attachment in
                try Object.installImporter(in: attachment)
                let module = try Object.import(
                    module: "_swift_python_runtime.stubs",
                    in: attachment,
                )
                let generate = try module(methodNamed: "generate")

                let metadata = try Object(encoding: schema, in: attachment)
                return try generate(metadata).decode(as: [String: String].self)
            }
        }
    }
}
