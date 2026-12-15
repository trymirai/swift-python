//
//  Created by Anton Spivak
//

internal import libcpython

enum ArgumentMatcher: Sendable, Equatable {
    case opaque
    case scalar(BuiltinType)
    case choices([String])
    case exported(String)
    case imported(String, String)
    case buffer(writable: Bool)
    case callable
    case module
    case iterator
    case asyncIterator
    case bytes
    case union([ArgumentMatcher])
    indirect case optional(ArgumentMatcher)

    static func validate(_ kinds: [Self]) throws {
        var seen = [Self]()
        for kind in kinds {
            for item in kind.alternatives {
                guard
                    item != .opaque,
                    !seen.contains(where: { $0.overlaps(item) })
                else {
                    throw Failure.binding("PythonUnion requires distinct, identifiable case types.")
                }
                seen.append(item)
            }
        }
    }

    private var alternatives: [Self] {
        switch self {
        case let .union(kinds):
            kinds.flatMap(\.alternatives)
        case let .optional(wrapped):
            wrapped.alternatives + [.scalar(.none)]
        default:
            [self]
        }
    }

    private func overlaps(_ other: Self) -> Bool {
        switch (self, other) {
        case (.scalar(.string), .choices), (.choices, .scalar(.string)):
            true
        case let (.choices(lhs), .choices(rhs)):
            lhs.contains(where: rhs.contains)
        default:
            self == other
        }
    }

    func accepts(_ decoder: borrowing Decoder) throws -> Bool {
        switch self {
        case .opaque:
            return true
        case let .optional(wrapped):
            if decoder.isNone {
                return true
            }
            return try wrapped.accepts(decoder)
        case let .union(cases):
            for kind in cases where try kind.accepts(decoder) {
                return true
            }
            return false
        case let .choices(values):
            guard unsafe CPython_ValueTypeOf(decoder.pointer) == CPython_ValueString
            else {
                return false
            }
            return try values.contains(decoder.string())
        case let .scalar(name):
            let kind = unsafe CPython_ValueTypeOf(decoder.pointer)
            switch name {
            case .string:
                return kind == CPython_ValueString
            case .integer:
                return kind == CPython_ValueInteger
            case .float:
                return kind == CPython_ValueFloat
            case .bool:
                return kind == CPython_ValueBool
            case .list:
                return kind == CPython_ValueSequence
            case .dictionary:
                return kind == CPython_ValueDictionary
            case .none:
                return kind == CPython_ValueNone
            }
        case .callable:
            return unsafe CPython_IsCallable(decoder.pointer)
        case .module:
            return unsafe CPython_IsModule(decoder.pointer)
        case .iterator:
            return unsafe CPython_IsIterator(decoder.pointer)
        case .asyncIterator:
            return unsafe CPython_IsAsyncIterator(decoder.pointer)
        case .bytes:
            return unsafe CPython_ValueTypeOf(decoder.pointer) == CPython_ValueBytes
        case let .buffer(writable):
            guard let array = try Interpreter.Storage.requireCurrent().arrayType
            else {
                throw Failure.closed
            }
            return unsafe try CPython_BufferIsSupported(
                decoder.pointer,
                writable ? 1 : 0,
                array.storage.pointer(),
            ) != 0
        case let .exported(key):
            let registry = try Interpreter.Storage.requireCurrent().requireClassRegistry()
            return try registry.matches(decoder.object(), key: key)
        case let .imported(module, name):
            let object = try decoder.object()
            let type = try Object.importClass(module: module, name: name, in: object)
            return unsafe CPython_HasType(object.pointer, type.pointer)
        }
    }
}
