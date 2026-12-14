//
//  Created by Anton Spivak
//

public extension Session {
    nonisolated func get<T: Decodable & Sendable & ~Copyable>(
        _ name: String,
        as type: T.Type = T.self,
        in context: Context? = nil,
        scope: any Sendable? = nil,
    ) async throws -> T {
        try await enqueue(in: context, scope: scope) { context in
            try context.get(name, as: type)
        }
    }

    nonisolated func set<T: Encodable & Sendable & ~Copyable>(
        _ value: consuming T,
        forKey name: String,
        in context: Context? = nil,
        scope: any Sendable? = nil,
    ) async throws {
        let transfer = Session.Transfer(consume value)

        try await withAttachment(in: context, scope: scope) { attachment in
            try attachment.context.set(transfer.take(), forKey: name)
        }
    }

    nonisolated func remove(
        _ name: String,
        in context: Context? = nil,
        scope: any Sendable? = nil,
    ) async throws {
        try await withAttachment(in: context, scope: scope) { attachment in
            try attachment.context.remove(name)
        }
    }
}
