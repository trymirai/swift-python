//
//  Created by Anton Spivak
//

internal import libcpython

extension Interpreter {
    borrowing func initialize(
        _ startup: Session.Startup,
        importPaths: [Runtime.Path],
        io: Session.StandardIO.Descriptors?,
        execution: Session.Operation,
    ) throws -> Output {
        let output = try execute(
            "initialize",
            source: StartupRequest(startup: startup, importPaths: importPaths),
            filename: nil,
            io: io,
            execution: execution,
        )

        try withAttached(execution: execution) { attachment in
            let namespace = try Context.currentNamespace(in: attachment)
            let storage = attachment.storage
            storage.namespace = unsafe try storage.references.retain(namespace.pointer)
        }

        return output
    }

    borrowing func evaluate(
        _ request: EvaluationRequest,
        execution: Session.Operation,
    ) throws -> Output {
        try execute(
            request.source.function,
            source: request,
            filename: request.filename,
            io: request.io,
            streamsOutput: execution.hasOutputHandler,
            execution: execution,
        )
    }

    @_lifetime(borrow owner)
    static func executionModule<Owner: ~Copyable & ~Escapable>(
        in owner: borrowing Owner,
    ) throws -> Object {
        try Object.import(module: "_swift_python_runtime.execution", in: owner)
    }

    private borrowing func execute<Request: Encodable>(
        _ function: String,
        source: Request,
        filename: String?,
        io: Session.StandardIO.Descriptors?,
        streamsOutput: Bool = false,
        execution: Session.Operation,
    ) throws -> Output {
        try withAttached(execution: execution) { attachment in
            let module = try Self.executionModule(in: attachment)
            let function = try module(methodNamed: function)

            let source = try Object(encoding: source, in: attachment)
            let filename = try Object(encoding: filename, in: attachment)
            let control = try execution.makeCallback(
                streamsOutput: streamsOutput,
                in: attachment,
            )

            let streams = try Object(encoding: io?.numbers, in: attachment)
            let result = unsafe try function.callInterruptibly(
                [source.pointer, filename.pointer, control.pointer, streams.pointer],
            )
            return try result.decode(as: Reply.self).outputOrThrow()
        }
    }
}

// MARK: - Interpreter.Source

extension Interpreter {
    enum Source: Sendable {
        case interactive(String)
        case script(String, arguments: [String])

        fileprivate var function: String {
            switch self {
            case .interactive:
                "evaluate"
            case .script:
                "run_script"
            }
        }
    }
}

// MARK: - Interpreter.StartupRequest

private extension Interpreter {
    struct StartupRequest: Encodable {
        let startup: Session.Startup
        let importPaths: [Runtime.Path]

        func encode(to encoder: inout Encoder) throws {
            switch startup {
            case let .source(source):
                try encoder.encode(source, forKey: "source")
            case let .module(module):
                try encoder.encode(module, forKey: "module")
            case let .project(directory, module):
                try encoder.encode(directory, forKey: "project")
                try encoder.encode(module, forKey: "module")
                try encoder.encode(importPaths.map(\.string), forKey: "import_paths")
            }
        }
    }
}

// MARK: - Interpreter.EvaluationRequest

extension Interpreter {
    struct EvaluationRequest: Encodable, Sendable {
        let source: Source
        let number: Int?

        // Python receives the filename and stream descriptors as separate arguments.
        let filename: String?
        let io: Session.StandardIO.Descriptors?

        func encode(to encoder: inout Encoder) throws {
            switch source {
            case let .interactive(source):
                try encoder.encode(source, forKey: "source")
                try encoder.encode(number, forKey: "number")
            case let .script(source, arguments):
                try encoder.encode(source, forKey: "source")
                try encoder.encode(arguments, forKey: "arguments")
            }
        }
    }
}

// MARK: - Interpreter.Reply

private extension Interpreter {
    struct Reply: Decodable {
        let output: Output
        let exception: ExceptionDetail?

        init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
            output = Output(
                stdout: try decoder.decode(String.self, at: 0),
                stderr: try decoder.decode(String.self, at: 1),
            )
            exception = try decoder.decode(ExceptionDetail?.self, at: 2)
        }

        func outputOrThrow() throws -> Output {
            if let exception {
                throw Failure(
                    kind: .exception(exception.name),
                    message: exception.message,
                    traceback: exception.traceback,
                    output: output,
                )
            }
            return output
        }
    }
}

// MARK: - Interpreter.ExceptionDetail

private extension Interpreter {
    struct ExceptionDetail: Decodable {
        let name: ExceptionName
        let message: String
        let traceback: String

        init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
            name = .init(rawValue: try decoder.decode(String.self, at: 0))
            message = try decoder.decode(String.self, at: 1)
            traceback = try decoder.decode(String.self, at: 2)
        }
    }
}
