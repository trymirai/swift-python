//
//  Created by Anton Spivak
//

public extension Reference {
    @_documentation(visibility: internal)
    func _pAwaitMethod<Result: Sendable>(
        _ name: String,
        arguments: [any Encodable & Sendable],
        keywords: [(String, any Encodable & Sendable)],
        decode: @escaping @Sendable (borrowing Object) throws -> Result,
    ) async throws -> Result {
        let call = ImportedCall(
            .instance(self),
            name: name,
            arguments: arguments,
            keywords: keywords,
            decode: decode,
        )

        return try await call.valueOnOwner()
    }
}

public extension _PImported {
    @_documentation(visibility: internal)
    static func _pAwaitMethod<Result: Sendable>(
        _ name: String,
        arguments: [any Encodable & Sendable],
        keywords: [(String, any Encodable & Sendable)],
        in session: Session? = nil,
        from parent: Context? = nil,
        scope: any Sendable? = nil,
        decode: @escaping @Sendable (borrowing Object) throws -> Result,
    ) async throws -> Result {
        let call = ImportedCall(
            .imported(Self.self),
            name: name,
            arguments: arguments,
            keywords: keywords,
            decode: decode,
        )
        return try await call.value(in: session, from: parent, scope: scope)
    }
}
