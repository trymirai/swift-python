//
//  Created by Anton Spivak
//

internal import libcpython

/// Reads a Python value without materializing an intermediate value tree.
@safe
public struct Decoder: ~Copyable, ~Escapable {
    let pointer: UnsafeMutablePointer<PyObject>

    @_lifetime(borrow owner)
    @unsafe
    init<Owner: ~Copyable & ~Escapable>(
        _ pointer: UnsafeMutablePointer<PyObject>,
        in owner: borrowing Owner,
    ) {
        unsafe self.pointer = pointer
    }

    @_lifetime(borrow self)
    public borrowing func object() throws -> Object {
        _ = try Interpreter.Storage.requireCurrent()
        return unsafe Object.retaining(pointer, in: self)
    }

    public borrowing func decode<T: Decodable & ~Copyable>(_ type: T.Type = T.self) throws -> T {
        let storage = try Interpreter.Storage.requireCurrent()

        // A custom decoder can recurse without ever entering a Python frame.
        guard unsafe Py_EnterRecursiveCall(" while decoding a Swift value") == 0 else {
            throw Object.failure("Recursive Python conversion.")
        }
        defer { Py_LeaveRecursiveCall() }

        return try T(from: self, in: Context(storage: storage))
    }

    // MARK: Scalar values

    public var isNone: Bool {
        unsafe CPython_ValueTypeOf(pointer) == CPython_ValueNone
    }

    public borrowing func bool() throws -> Bool {
        try requireValueType(CPython_ValueBool, expected: "bool")
        return unsafe PyObject_IsTrue(pointer) != 0
    }

    public borrowing func integer<T: FixedWidthInteger>(_ type: T.Type = T.self) throws -> T {
        try requireValueType(CPython_ValueInteger, expected: "int")

        func exactInteger(_ value: some BinaryInteger) throws -> T {
            try Object.checkError("Python integer is out of range.")

            guard let result = T(exactly: value) else {
                throw Failure.integerOverflow(for: type)
            }
            return result
        }

        if T.bitWidth > 64 {
            return try wideInteger(type)
        }
        if T.isSigned {
            return unsafe try exactInteger(PyLong_AsLongLong(pointer))
        }
        return unsafe try exactInteger(PyLong_AsUnsignedLongLong(pointer))
    }

    private borrowing func wideInteger<T: FixedWidthInteger>(_ type: T.Type) throws -> T {
        // An int subclass can override __str__. Format the underlying integer instead.
        let integer = unsafe try Object.take(PyNumber_Index(pointer), in: self)
        let text = unsafe try Object.take(PyObject_Str(integer.pointer), in: self)

        guard let value = T(try text.string(), radix: 10) else {
            throw Failure.integerOverflow(for: type)
        }
        return value
    }

    public borrowing func double() throws -> Double {
        let value: Double = switch try checkedValueType() {
        case CPython_ValueInteger:
            unsafe PyLong_AsDouble(pointer)
        case CPython_ValueFloat:
            unsafe PyFloat_AsDouble(pointer)
        default:
            throw mismatch("float")
        }

        try Object.checkError("Unable to decode a Python float.")
        return value
    }

    public borrowing func string() throws -> String {
        try requireValueType(CPython_ValueString, expected: "str")
        let value = unsafe Object.retaining(pointer, in: self)
        return try value.string()
    }

    // MARK: Containers and fields

    public var count: Int {
        get throws {
            let kind = try checkedValueType()
            guard kind == CPython_ValueSequence || kind == CPython_ValueDictionary else {
                throw mismatch("list, tuple or dict")
            }

            return try containerCount()
        }
    }

    public borrowing func decode<T: Decodable & ~Copyable>(
        _ type: T.Type,
        forKey key: String,
    ) throws -> T {
        try item(.string(key)).get(as: type)
    }

    public borrowing func decode<T: Decodable & ~Copyable>(
        _ type: T.Type,
        at index: Int,
    ) throws -> T {
        try item(.index(index)).get(as: type)
    }

    public borrowing func keys() throws -> [String] {
        try requireValueType(CPython_ValueDictionary, expected: "dict")
        let keys = unsafe try Object.take(PyDict_Keys(pointer), in: self)
        return try keys.decode(as: [String].self)
    }

    // MARK: Container traversal

    borrowing func sequenceCount() throws -> Int {
        try requireValueType(CPython_ValueSequence, expected: "list or tuple")
        return try containerCount()
    }

    private borrowing func containerCount() throws -> Int {
        let count = unsafe PyObject_Length(pointer)
        guard count >= 0 else {
            throw Object.failure("Unable to read a Python container.")
        }
        return count
    }

    // Each element needs an owned reference because conversion can mutate the list.
    borrowing func mapSequence<Element>(
        count: Int,
        _ transform: (borrowing Object) throws -> Element,
    ) throws -> [Element] {
        try (0 ..< count).map { index in
            let item = unsafe try Object.take(PySequence_GetItem(pointer, index), in: self)
            return try transform(item)
        }
    }

    borrowing func dictionary<Element: Decodable>(
        of type: Element.Type,
    ) throws -> [String: Element] {
        let keys = try keys()
        var result = [String: Element](minimumCapacity: keys.count)

        // Swift's canonical Unicode equality can merge distinct Python strings.
        for key in keys {
            guard result.index(forKey: key) == nil else {
                throw Failure(
                    .valueError,
                    message: "Python dictionary keys collide in Swift: \(key.debugDescription).",
                )
            }
            result[key] = try decode(type, forKey: key)
        }
        return result
    }

    // MARK: Lookup and validation

    @_lifetime(borrow self)
    private borrowing func item(_ key: Object.Item.Key) -> Object.Item {
        unsafe Object.Item(container: pointer, key: key, in: self)
    }

    private borrowing func checkedValueType() throws -> CPython_ValueType {
        _ = try Interpreter.Storage.requireCurrent()
        return unsafe CPython_ValueTypeOf(pointer)
    }

    private borrowing func requireValueType(_ type: CPython_ValueType, expected: String) throws {
        guard try checkedValueType() == type else {
            throw mismatch(expected)
        }
    }

    func mismatch(_ expected: String) -> Failure {
        Failure(.typeError, message: "Expected Python \(expected).")
    }
}
