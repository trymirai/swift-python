//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Reference

/// Keeps a Python object alive in its interpreter generation.
/// Reset or close invalidates the reference.
public struct Reference: Sendable {
    let storage: Storage

    init(storage: Storage) {
        self.storage = storage
    }

    init(builtin: BuiltinType) throws {
        self = try CurrentContext.run { context in
            let builtins = try context.import(module: "builtins")
            return try builtins.value(forAttribute: builtin.rawValue).decode()
        }
    }

    /// Accesses the object synchronously inside its session or a Swift export.
    /// Async Swift exports attach their interpreter for the duration of this call.
    public borrowing func callAsFunction<Result: ~Copyable>(
        _ body: (borrowing Object) throws -> Result,
    ) throws -> Result {
        try self { object, _ in try body(object) }
    }

    /// Borrows the object and its context for the same synchronous access.
    public borrowing func callAsFunction<Result: ~Copyable>(
        _ body: (borrowing Object, borrowing Context) throws -> Result,
    ) throws -> Result {
        try withContext { context in
            try context.checkAccess()
            return try body(retained(in: context), context)
        }
    }

    // Some conversions need the reference's interpreter without loading the object.
    borrowing func withContext<Result: ~Copyable>(
        _ body: (borrowing Context) throws -> Result,
    ) throws -> Result {
        try CurrentContext.run { context in
            try context.references.requireSameGeneration(as: storage.references)
            return try body(context)
        }
    }

    @_lifetime(borrow context)
    func resolve(in context: borrowing Context) throws -> Object {
        let state = try context.checkAccess()
        return try object(in: state.references, scopedTo: context)
    }

    @_lifetime(borrow owner)
    func object<Owner: ~Copyable & ~Escapable>(
        in references: Reference.Store,
        scopedTo owner: borrowing Owner,
    ) throws -> Object {
        try references.requireSameGeneration(as: storage.references)
        return try retained(in: owner)
    }

    @_lifetime(borrow owner)
    private func retained<Owner: ~Copyable & ~Escapable>(
        in owner: borrowing Owner,
    ) throws -> Object {
        let pointer = unsafe try storage.pointer()
        return unsafe Object.retaining(pointer, in: owner)
    }

    static func wrongInterpreter() -> Failure {
        Failure(
            .referenceError,
            message: "A Python reference cannot be used in a different interpreter.",
        )
    }
}

// MARK: Encodable

extension Reference: Encodable {
    public func encode(to encoder: inout Encoder) throws {
        let state = try Interpreter.Storage.requireCurrent()
        try encoder.encode(object(in: state.references, scopedTo: self))
    }
}

// MARK: Decodable

extension Reference: Decodable {
    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        let state = try Interpreter.Storage.requireCurrent()
        self = unsafe try state.references.retain(decoder.pointer)
    }
}

// MARK: Reference.Storage

extension Reference {
    final class Storage: Sendable {
        let references: Reference.Store
        private let token: UInt64

        init(references: Reference.Store, token: UInt64) {
            self.references = references
            self.token = token
        }

        deinit {
            references.release(token)
        }

        @unsafe
        func pointer() throws -> UnsafeMutablePointer<PyObject> {
            unsafe try references.pointer(token)
        }
    }
}
