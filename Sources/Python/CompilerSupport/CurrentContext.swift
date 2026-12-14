//
//  Created by Anton Spivak
//

// MARK: - CurrentContext

struct CurrentContext: Sendable {
    // Callbacks may enter only idle sessions. Only async exports may reattach
    // to the originating interpreter after suspension.
    @TaskLocal
    private static var current: Self?

    private let invocation: Context.Invocation
    private let allowsExport: Bool

    static var callbackOwner: SerialOperations? {
        current?.invocation.operations
    }

    static func withCallback<Result>(
        on operations: SerialOperations,
        export: Context.Invocation? = nil,
        _ body: () async throws -> Result,
    ) async rethrows -> Result {
        let invocation = export ?? Context.Invocation()
        invocation.enter(operations)
        defer { invocation.finish() }

        let context = Self(invocation: invocation, allowsExport: export != nil)
        return try await $current.withValue(context, operation: body)
    }

    // A nested session keeps the reentry guard without inheriting access to the caller's Python.
    private static var withoutCurrentExport: Self? {
        exportInvocation.map { Self(invocation: $0, allowsExport: false) }
    }

    static func withoutExport<Result>(_ body: () async throws -> Result) async rethrows -> Result {
        guard let masked = withoutCurrentExport else {
            return try await body()
        }
        return try await $current.withValue(masked, operation: body)
    }

    static func withoutExport<Result>(_ body: () throws -> Result) rethrows -> Result {
        guard let masked = withoutCurrentExport else {
            return try body()
        }
        return try $current.withValue(masked, operation: body)
    }

    // A task can start on an attached thread without owning its attachment.
    static func run<Result: ~Copyable>(
        _ body: (borrowing Context) throws -> Result,
    ) throws -> Result {
        if PThread.Scope.current?.matchesTask == true {
            return try body(Context())
        }
        return try callback().withContext(body)
    }

    static func callback() throws -> Interpreter.Control.ExportCall {
        guard let callback = try activeExport() else {
            throw Failure.closed
        }
        return callback
    }

    static func activeExport() throws -> Interpreter.Control.ExportCall? {
        guard let invocation = exportInvocation else {
            return nil
        }

        let callback = try invocation.callback()
        try callback.checkActive()
        return callback
    }

    private static var exportInvocation: Context.Invocation? {
        guard let current, current.allowsExport else {
            return nil
        }
        return current.invocation
    }
}
