//
//  Created by Anton Spivak
//

// MARK: - TypeForm

/// A Python type expression for a result of type `Value`.
///
/// An exported generic function receives the expression exactly as Python supplied it.
/// Its implementation decides which forms it supports, including parameterized types
/// and unions, and how to construct the corresponding result.
public struct TypeForm<Value: Decodable>: Encodable, Sendable {
    private let reference: Reference

    /// Creates a Python type expression for Int, String, Bool or Double in the current interpreter.
    public init(_ type: Value.Type) throws {
        guard let builtin = BuiltinType(native: type) else {
            throw Failure(.typeError, message: "No Python type registered for \(type).")
        }
        reference = try Reference(builtin: builtin)
    }

    /// Borrows the original Python type expression synchronously.
    public borrowing func callAsFunction<Result: ~Copyable>(
        _ body: (borrowing Object) throws -> Result,
    ) throws -> Result {
        try reference(body)
    }

    /// Borrows the type expression and its context for the same synchronous access.
    public borrowing func callAsFunction<Result: ~Copyable>(
        _ body: (borrowing Object, borrowing Context) throws -> Result,
    ) throws -> Result {
        try reference(body)
    }

    /// Converts an already constructed Python result to the caller's Swift result type.
    public func decode<Source: Encodable>(_ source: Source) throws -> Value {
        try reference.withContext { python in
            try python.encode(source).decode(as: Value.self)
        }
    }

    public func encode(to encoder: inout Encoder) throws {
        try encoder.encode(reference)
    }
}

// MARK: Decodable

extension TypeForm: Decodable where Value == Reference {
    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        reference = try decoder.decode()
    }
}
