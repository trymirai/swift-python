//
//  Created by Anton Spivak
//

internal import libcpython

public extension Object {
    @_lifetime(borrow owner)
    internal init<T: Encodable & ~Copyable, Owner: ~Copyable & ~Escapable>(
        encoding value: borrowing T,
        in owner: borrowing Owner,
    ) throws {
        guard unsafe Py_EnterRecursiveCall(" while encoding a Swift value") == 0 else {
            throw Self.failure("Recursive Swift conversion.")
        }
        defer { Py_LeaveRecursiveCall() }

        var encoder = Encoder(in: owner)
        try value.encode(to: &encoder)
        self = unsafe try Object(owned: encoder.take(), in: owner)
    }

    /// Discards the result of a void-returning Swift binding.
    @_documentation(visibility: internal)
    borrowing func decode(as type: Void.Type) throws {
        _ = try Interpreter.Storage.requireCurrent()
    }

    borrowing func decode<T: Decodable & ~Copyable>(
        as type: T.Type = T.self,
    ) throws -> T {
        let decoder = unsafe Decoder(pointer, in: self)
        return try decoder.decode(type)
    }
}

extension Object {
    borrowing func string() throws -> String {
        String(copying: try utf8())
    }

    borrowing func value() throws -> Value {
        let kind = unsafe CPython_ValueTypeOf(pointer)
        switch kind {
        case CPython_ValueNone:
            return .none
        case CPython_ValueBool:
            return .bool(unsafe PyObject_IsTrue(pointer) == 1)
        case CPython_ValueInteger:
            let value = unsafe PyLong_AsLongLong(pointer)
            try Self.checkError("A Swift integer argument exceeds Int64.")
            return .integer(value)
        case CPython_ValueFloat:
            return .float(unsafe PyFloat_AsDouble(pointer))
        case CPython_ValueString:
            return .string(try string())
        case CPython_ValueBytes:
            return .bytes(try copiedBytes())
        case CPython_ValueSequence, CPython_ValueDictionary:
            return try copyContainer(kind)
        default:
            throw Failure(
                .typeError,
                message: "This Python value cannot be passed to Swift.",
            )
        }
    }

    private borrowing func copyContainer(_ kind: CPython_ValueType) throws -> Value {
        guard unsafe Py_EnterRecursiveCall(" while copying a Python container") == 0 else {
            throw Self.failure("Recursive Python conversion.")
        }
        defer { Py_LeaveRecursiveCall() }

        try enterContainer()
        defer { unsafe Py_ReprLeave(pointer) }

        let decoder = unsafe Decoder(pointer, in: self)
        if kind == CPython_ValueDictionary {
            return .dictionary(try decoder.dictionary(of: Value.self))
        }

        let count = unsafe PySequence_Size(pointer)
        guard count >= 0 else {
            throw Self.failure("Unable to read a Python sequence.")
        }
        return .list(try decoder.mapSequence(count: count) { try $0.value() })
    }

    // Only ancestors form a cycle. Siblings can refer to the same container.
    private borrowing func enterContainer() throws {
        let entered = unsafe Py_ReprEnter(pointer)
        guard entered >= 0 else {
            throw Self.failure("Unable to track a Python container.")
        }
        guard entered == 0 else {
            throw Failure(.valueError, message: "A cyclic container cannot be copied to Swift.")
        }
    }
}

// MARK: Object + Python bytes

extension Object {
    @_lifetime(borrow attachment)
    init(bytes: Span<UInt8>, in attachment: borrowing Interpreter.Attachment) throws {
        self = unsafe try Self.take(Self.copyBytes(bytes), in: attachment)
    }

    @unsafe
    static func copyBytes(_ bytes: Span<UInt8>) -> UnsafeMutablePointer<PyObject>? {
        // CPython copies the bytes before this borrow ends.
        bytes.withUnsafeBytes { buffer in
            unsafe PyBytes_FromStringAndSize(
                buffer.baseAddress?.assumingMemoryBound(to: CChar.self),
                buffer.count,
            )
        }
    }

    private borrowing func copiedBytes() throws -> [UInt8] {
        let span = try bytes()
        return span.withUnsafeBufferPointer { unsafe Array($0) }
    }

    @_lifetime(borrow self)
    private borrowing func bytes() throws -> Span<UInt8> {
        var bytes: UnsafeMutablePointer<CChar>?
        var count = 0
        guard
            unsafe PyBytes_AsStringAndSize(pointer, &bytes, &count) == 0,
            let bytes = unsafe bytes
        else {
            throw Self.failure("Unable to read a Python bytes value.")
        }

        // The exact bytes object stays alive and immutable for the duration of this borrow.
        let span = unsafe Span<UInt8>(
            _unsafeStart: UnsafeRawPointer(bytes).assumingMemoryBound(to: UInt8.self),
            count: count,
        )
        return unsafe _overrideLifetime(span, borrowing: self)
    }
}
