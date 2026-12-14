//
//  Created by Anton Spivak
//

internal import libcpython

extension Object {
    @safe
    struct Item: ~Copyable, ~Escapable {
        enum Key {
            // A missing name raises NameError. A missing dictionary key raises KeyError.
            case name(String)
            case string(String)
            case index(Int)
        }

        private let container: UnsafeMutablePointer<PyObject>
        private let key: Key

        @_lifetime(borrow owner)
        @unsafe
        init<Owner: ~Copyable & ~Escapable>(
            container: UnsafeMutablePointer<PyObject>,
            key: Key,
            in owner: borrowing Owner,
        ) {
            unsafe self.container = container
            self.key = key
        }

        borrowing func get<T: Decodable & ~Copyable>(as type: T.Type = T.self) throws -> T {
            let value = unsafe try Object(owned: newReference(), in: self)
            return try value.decode(as: type)
        }

        // A decoder can mutate the container, so it needs its own reference to the item.
        @unsafe
        borrowing func newReference() throws -> UnsafeMutablePointer<PyObject> {
            _ = try Interpreter.Storage.requireCurrent()

            guard let value = unsafe try lookup() else {
                throw missing()
            }
            return unsafe value
        }

        @unsafe
        private borrowing func lookup() throws -> UnsafeMutablePointer<PyObject>? {
            // Only exact lists and tuples bypass the Python mapping protocol.
            if
                case let .index(index) = key,
                unsafe CPython_ValueTypeOf(container) == CPython_ValueSequence
            {
                return unsafe PySequence_GetItem(container, index)
            }

            let key = try encodedKey()
            return unsafe PyObject_GetItem(container, key.pointer)
        }

        borrowing func set<T: Encodable & ~Copyable>(_ value: borrowing T) throws {
            _ = try Interpreter.Storage.requireCurrent()
            let value = try Object(encoding: value, in: self)
            try set(value)
        }

        borrowing func set(_ value: borrowing Object) throws {
            _ = try Interpreter.Storage.requireCurrent()
            let key = try encodedKey()

            try Object.check(
                unsafe PyObject_SetItem(container, key.pointer, value.pointer),
                "Unable to set a Python variable.",
            )
        }

        borrowing func remove() throws {
            _ = try Interpreter.Storage.requireCurrent()
            let key = try encodedKey()
            guard unsafe PyObject_DelItem(container, key.pointer) == 0 else {
                throw missing()
            }
        }

        @_lifetime(borrow self)
        private borrowing func encodedKey() throws -> Object {
            switch key {
            case let .name(value), let .string(value):
                try Object(encoding: value, in: self)
            case let .index(value):
                try Object(encoding: value, in: self)
            }
        }

        private borrowing func missing() -> any Swift::Error {
            if case let .name(name) = key, CPython_IsKeyError() != 0 {
                PyErr_Clear()
                return Failure(
                    .nameError,
                    message: "Python name '\(name)' is not defined.",
                )
            }
            return Object.failure("Unable to access a Python variable.")
        }
    }
}
