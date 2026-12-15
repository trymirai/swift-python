//
//  Created by Anton Spivak
//

internal import _NIOFileSystem
internal import libcpython
internal import SystemPackage

// MARK: - Stubs

/// Generates Python interface files for a selected set of exported modules.
/// Module source is inspected without executing it or calling Swift exports.
public struct Stubs: Sendable {
    private let modules: [any ModuleHost.Type]

    /// Selects modules using the same export catalog as the runtime.
    /// Construction does not start Python or perform filesystem operations.
    public init(_ modules: [any ModuleHost.Type]) {
        self.modules = modules
    }

    /// Replaces an absolute output directory with a tree of UTF-8 `.pyi` files.
    ///
    /// Use a dedicated directory. Publication replaces all existing contents at once.
    /// Expressions whose type cannot be inferred from source appear as `object`.
    public func write(to directory: String) async throws {
        let destination = try Runtime.Path(directory).file.lexicallyNormalized()
        guard destination.lastComponent != nil else {
            throw Failure("The stubs directory cannot be the filesystem root.")
        }

        let definitions = try ModuleDefinition.Catalog.resolve(modules)
        try Task.checkCancellation()

        let schema = try ExportPlan.schema(for: definitions)
        let sources = try await Renderer().render(schema)
        try Task.checkCancellation()

        try await Self.publish(sources, to: destination)
    }

    private static func publish(
        _ sources: [String: String],
        to destination: FilePath,
    ) async throws {
        let files = FileSystem.shared
        let parent = destination.removingLastComponent()
        try await files.createDirectory(at: parent, withIntermediateDirectories: true)

        let staged = try await files.createTemporaryDirectory(
            template: parent.appending(".swift-python-stubs-XXXXXXXX"),
        )
        // After a successful swap the staging path holds the previous directory.
        defer { await Staging.discard(staged) }

        try await write(sources, to: staged)
        try Task.checkCancellation()

        try replaceDirectory(at: destination, with: staged)
    }

    private static func replaceDirectory(at destination: FilePath, with staged: FilePath) throws {
        let status = unsafe staged.withPlatformString { path in
            unsafe destination.withPlatformString { target in
                unsafe CPython_PublishDirectory(path, target)
            }
        }
        guard status == 0 else {
            throw Errno(rawValue: status)
        }
    }

    private static func write(_ sources: [String: String], to destination: FilePath) async throws {
        let files = FileSystem.shared

        let sorted = sources.sorted { left, right in left.key < right.key }
        for (name, source) in sorted {
            try Task.checkCancellation()
            let path = destination.appending(name)
            try await files.createDirectory(
                at: path.removingLastComponent(),
                withIntermediateDirectories: true,
            )
            try await source.write(toFileAt: path, options: .newFile(replaceExisting: false))
        }
    }
}
