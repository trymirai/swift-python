//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Array + Encodable

extension Array: Encodable where Element: Encodable {
    public func encode(to encoder: inout Encoder) throws {
        try encoder.encode(self)
    }
}

// MARK: - Array + Decodable

extension Array: Decodable where Element: Decodable {
    public init(from decoder: borrowing Decoder, in _: borrowing Context) throws {
        let count = try decoder.sequenceCount()

        if
            Element.self == Int.self,
            let integers = try decoder.integers(count: count) as? [Element]
        {
            self = integers
            return
        }

        self = try decoder.mapSequence(count: count) { try $0.decode(as: Element.self) }
    }
}

private extension Decoder {
    borrowing func integers(count: Int) throws -> [Int] {
        let isList = unsafe CPython_IsList(pointer)
        return try (0 ..< count).map { try integer(at: $0, isList: isList) }
    }

    // The list or tuple owns the item. After the integer check, PyLong_AsSsize_t
    // cannot call back into Python and invalidate the borrow.
    private borrowing func integer(at index: Int, isList: Bool) throws -> Int {
        let value = unsafe try Object.require(
            isList ? PyList_GetItem(pointer, index) : PyTuple_GetItem(pointer, index),
            "Invalid sequence index.",
        )
        guard unsafe CPython_ValueTypeOf(value) == CPython_ValueInteger else {
            throw mismatch("int")
        }

        let integer = unsafe PyLong_AsSsize_t(value)
        if integer == -1 {
            try Object.checkError("Python integer is out of range.")
        }
        return integer
    }
}
