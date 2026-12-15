//
//  Created by Anton Spivak
//

// MARK: - ImportedCall

// An immutable description of the Swift-to-Python call. A delivery owns the mutable
// result and any waiter, so routing never transfers borrowed objects between tasks.
struct ImportedCall<Result: Sendable>: Sendable {
    let receiver: Receiver
    private let name: String?

    private let arguments: [any Encodable & Sendable]
    private let keywords: [(String, any Encodable & Sendable)]

    let decode: @Sendable (borrowing Object) throws -> Result

    init(
        _ receiver: Receiver,
        name: String?,
        arguments: [any Encodable & Sendable],
        keywords: [(String, any Encodable & Sendable)],
        decode: @escaping @Sendable (borrowing Object) throws -> Result,
    ) {
        self.receiver = receiver
        self.name = name

        self.arguments = arguments
        self.keywords = keywords

        self.decode = decode
    }

    init<Value: Decodable & Sendable & ~Copyable>(
        _ receiver: Receiver,
        arguments: [any Encodable & Sendable],
        keywords: [(String, any Encodable & Sendable)],
        as type: Value.Type,
    ) where Result == Session.Transfer<Value> {
        self.init(
            receiver,
            name: nil,
            arguments: arguments,
            keywords: keywords,
            decode: { try Session.Transfer($0.decode(as: type)) },
        )
    }

    var awaitsResult: Bool {
        // A constructor returns its instance even if the instance implements __await__.
        if case .type = receiver, name == nil {
            return false
        }
        return true
    }

    @_lifetime(borrow attachment)
    func invoke(in attachment: borrowing Interpreter.Attachment) throws -> Object {
        let object = try receiver.object(in: attachment)
        let function = if let name {
            try object(methodNamed: name)
        } else {
            consume object
        }

        let value = try function(arguments: arguments, keywords: keywords)
        return unsafe _overrideLifetime(consume value, borrowing: attachment)
    }
}

// MARK: ImportedCall.Receiver

extension ImportedCall {
    enum Receiver: Sendable {
        case instance(Reference)
        case type(module: String, name: String)

        static func imported<Type: _PImported>(_ type: Type.Type) -> Self {
            .type(module: type._pImport.module, name: type._pImport.name)
        }

        var generation: Reference.Store? {
            switch self {
            case let .instance(reference):
                reference.storage.references
            case .type:
                nil
            }
        }

        @_lifetime(borrow attachment)
        func object(in attachment: borrowing Interpreter.Attachment) throws -> Object {
            switch self {
            case let .instance(reference):
                try reference.object(in: attachment.storage.references, scopedTo: attachment)
            case let .type(module, name):
                try Object.importClass(module: module, name: name, in: attachment)
            }
        }
    }
}
