//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - _PReference

/// Access to an interpreter-owned value, scoped to the same generation as its reference.
@_documentation(visibility: internal)
public protocol _PReference: Encodable, Decodable, Sendable {
    var reference: Reference { get }
}

public extension _PReference {
    borrowing func callAsFunction<Result: ~Copyable>(
        _ body: (borrowing Object) throws -> Result,
    ) throws -> Result {
        try reference(body)
    }

    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(reference)
    }
}

// MARK: - Callable

/// A checked reference to a Python callable.
public struct Callable: _PReference {
    public let reference: Reference

    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        guard unsafe CPython_IsCallable(decoder.pointer) else {
            throw decoder.mismatch("Callable")
        }
        reference = try decoder.decode()
    }
}

// MARK: - Module

/// A checked reference to a Python module.
public struct Module: _PReference {
    public let reference: Reference

    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        guard unsafe CPython_IsModule(decoder.pointer) else {
            throw decoder.mismatch("Module")
        }
        reference = try decoder.decode()
    }
}

// MARK: - Iterator

/// A checked reference to a Python iterator.
public struct Iterator: _PReference {
    public let reference: Reference

    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        guard unsafe CPython_IsIterator(decoder.pointer) else {
            throw decoder.mismatch("Iterator")
        }
        reference = try decoder.decode()
    }
}

// MARK: - AsyncIterator

/// A checked reference to a Python asynchronous iterator.
public struct AsyncIterator: _PReference {
    public let reference: Reference

    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        guard unsafe CPython_IsAsyncIterator(decoder.pointer)
        else {
            throw decoder.mismatch("AsyncIterator")
        }
        reference = try decoder.decode()
    }
}
