//
//  Created by Anton Spivak
//

// The runtime shares this trusted installer interpreter across its sessions.
actor PackageService {
    private static let moduleName: String = "_swift_python_runtime.packaging"

    private nonisolated let executor: Interpreter.Executor
    private nonisolated let preparations: SerialOperations = .init()

    private var interpreter: Interpreter?
    private var configuration: Environment.Configuration?

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        unsafe executor.asUnownedSerialExecutor()
    }

    init() throws {
        executor = try Interpreter.Executor()
    }

    isolated deinit {
        interpreter = nil
        executor.finish()
    }

    func open(
        packages: [Runtime.PackageSource.Resolved],
        options: Options,
    ) throws -> Environment.Configuration {
        if let configuration {
            return configuration
        }

        let interpreter = try Interpreter()
        let configuration = try interpreter.withAttached { attachment in
            try Self.configure(packages, options: options, in: attachment)
        }

        self.interpreter = consume interpreter
        self.configuration = configuration
        return configuration
    }

    // MARK: Package sources

    private static func configure(
        _ packages: [Runtime.PackageSource.Resolved],
        options: Options,
        in attachment: borrowing Interpreter.Attachment,
    ) throws -> Environment.Configuration {
        try Object.installImporter(in: attachment)
        let resolved = try options.resolved(in: attachment)

        let module = try Object.import(module: moduleName, in: attachment)
        let configure = try module(methodNamed: "configure")
        let options = try Object(encoding: resolved, in: attachment)

        return try withEncodedSources(packages, in: attachment) { sources, reader in
            try configure(options, sources, reader).decode(as: Environment.Configuration.self)
        }
    }

    func configuration(
        for packages: [Runtime.PackageSource.Resolved],
    ) throws -> Environment.Configuration {
        try withFunction("describe_sources") { describe, attachment in
            try Self.withEncodedSources(packages, in: attachment) { sources, reader in
                try describe(sources, reader).decode(as: Environment.Configuration.self)
            }
        }
    }

    private static func withEncodedSources(
        _ packages: [Runtime.PackageSource.Resolved],
        in attachment: borrowing Interpreter.Attachment,
        _ body: (borrowing Object, borrowing Object) throws -> Environment.Configuration,
    ) throws -> Environment.Configuration {
        let sources = try Object(encoding: packages, in: attachment)
        let reader = try Object.makeFunction(
            Runtime.PackageSource.Reader(packages),
            in: attachment,
        )
        return try body(sources, reader)
    }

    // MARK: Project preparation

    func projectPackageSource(
        at project: Runtime.Path,
    ) throws -> Runtime.PackageSource.Resolved? {
        let path = try withFunction("project_package_source") { findSource, _ in
            try findSource(project.string).decode(as: String?.self)
        }
        return try path.map { .directory(try Runtime.Path($0)) }
    }

    nonisolated func projectRequirements(
        at project: Runtime.Path,
        target: [String: String] = [:],
        interruption: Interruption,
    ) async throws -> [String] {
        let inputs = try await Request.readingProject(at: project, target: target)
        return try await request(inputs, interruption: interruption)
    }

    // A shared preparation holds its reservation from manifest read through publication.
    nonisolated func withSharedPreparation<Result>(
        _ prepare: (Interruption) async throws -> Result,
    ) async throws -> Result {
        try await preparations.withReservation {
            try await Interruption().run(prepare)
        }
    }

    // MARK: Python requests

    // The caller keeps interruption active until the operation is ready to publish.
    func request<Reply: Decodable & Sendable>(
        _ request: Request<Reply>,
        interruption: Interruption,
    ) throws -> Reply {
        try interruption.check()

        return try withFunction(request.function) { function, attachment in
            let argument = try Object(encoding: request, in: attachment)

            return try interruption.withEvaluation(in: attachment.storage.key) {
                let result = unsafe try function.callInterruptibly([argument.pointer])
                return try result.decode(as: Reply.self)
            }
        }
    }

    private func withFunction<Result: Sendable>(
        _ name: String,
        _ body: (borrowing Object, borrowing Interpreter.Attachment) throws -> Result,
    ) throws -> Result {
        switch interpreter {
        case let .some(interpreter):
            try interpreter.withAttached { attachment in
                let module = try Object.import(module: Self.moduleName, in: attachment)
                let function = try module(methodNamed: name)
                return try body(function, attachment)
            }
        case .none:
            throw Failure.closed
        }
    }

    // MARK: Manifest coding

    func encodeManifest(_ manifest: some Encodable & Sendable) throws -> String {
        try withFunction("encode_manifest") { encode, attachment in
            let value = try Object(encoding: manifest, in: attachment)
            return try encode(value).string()
        }
    }

    func decodeManifest<Result: Decodable & Sendable>(
        _ bytes: [UInt8],
        as type: Result.Type,
    ) throws -> Result {
        try withFunction("decode_manifest") { decode, attachment in
            let data = try Object(bytes: bytes.span, in: attachment)
            return try decode(data).decode(as: type)
        }
    }
}
