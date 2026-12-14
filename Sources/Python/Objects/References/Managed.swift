//
//  Created by Anton Spivak
//

// MARK: - Managed

/// Retains the exported instance's Python wrapper until the session resets or closes.
/// Resolving the instance after either operation throws.
public struct Managed<Instance: _PClass>: Sendable {
    private let session: Session
    private let reference: Reference

    public init(_ instance: borrowing Instance) throws {
        let context = try Context()
        session = try context.requireSession()
        reference = try context.encode(instance).decode(as: Reference.self)
    }

    public func callAsFunction<Result: Sendable & ~Copyable>(
        _ body: @Sendable (borrowing Instance) throws -> Result,
    ) async throws -> Result {
        try await session.enqueue(generation: reference.storage.references) { context in
            try body(resolve(in: context))
        }
    }

    private func resolve(in context: borrowing Context) throws -> Instance {
        try context.object(reference).decode(as: Instance.self)
    }
}

public extension Managed where Instance: Sendable {
    /// Resolves the instance on its session and retains its wrapper across suspension.
    func callAsFunction<Result: Sendable & ~Copyable>(
        _ body: @Sendable (borrowing Instance) async throws -> Result,
    ) async throws -> Result {
        let instance = try await session
            .enqueue(generation: reference.storage.references) { context in
                try resolve(in: context)
            }

        defer { withExtendedLifetime(reference) {} }
        return try await body(instance)
    }
}
