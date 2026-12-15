//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
public import SystemPackage

// MARK: Runtime + Scripts

public extension Runtime {
    /// Runs a UTF-8 script in a fresh subinterpreter with top-level await and PEP 723 dependencies.
    ///
    /// The script's parent directory is included in its module search path.
    /// Omit `environmentDirectory` for a temporary environment. The session closes on every outcome.
    func run(
        script path: String,
        scope: any Sendable? = nil,
        arguments: [String] = [],
        environmentDirectory: String? = nil,
        importPaths: [String] = [],
        modules: [any ModuleHost.Type] = [],
        redirecting redirects: [Session.Stream: FilePath] = [:],
        _ output: (@Sendable (Output.Stream, String) -> Void)? = nil,
    ) async throws -> Execution {
        let file = try Path(path).file
        let source = try await Self.readScript(at: file)

        let definitions = try ModuleDefinition.Catalog.resolve(modules)
        let requirements = try await scriptRequirements(source)

        let session = try await session(
            directory: file.removingLastComponent().string,
            environmentDirectory: environmentDirectory,
            importPaths: importPaths,
            moduleDefinitions: definitions,
            requirements: requirements,
        )
        defer { await session.close() }

        return try await session.run(
            .script(source, arguments: arguments),
            scope: scope,
            filename: path,
            redirecting: redirects,
            output: output,
        )
    }
}

extension Runtime {
    private static func readScript(at file: FilePath) async throws -> String {
        try await FileSystem.shared.withFileHandle(forReadingAt: file) { handle in
            let buffer = try await handle.readToEnd(maximumSizeAllowed: .unlimited)
            return try decodeScript(buffer.readableBytesView)
        }
    }

    private static func decodeScript(_ bytes: some Collection<UInt8>) throws -> String {
        let bomLength = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        guard let source = String(validating: bytes.dropFirst(bomLength), as: UTF8.self) else {
            throw Failure("Python script source must be UTF-8.")
        }
        return source
    }

    private func scriptRequirements(_ source: String) async throws -> [String] {
        // Scripts without package metadata can run without a service interpreter.
        guard source.contains("# /// script") else {
            return []
        }

        return try await withPackageService { service, _, interruption in
            try await service.request(
                .script(source: source),
                interruption: interruption,
            )
        }
    }
}
