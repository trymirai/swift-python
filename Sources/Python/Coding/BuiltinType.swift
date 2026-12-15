//
//  Created by Anton Spivak
//

enum BuiltinType: String, Sendable {
    case string = "str"
    case integer = "int"
    case float
    case bool
    case list
    case dictionary = "dict"
    case none = "None"

    // Native type forms have one canonical Swift result type per Python scalar.
    init?<T: ~Copyable & ~Escapable>(native type: T.Type) {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(String.self):
            self = .string
        case ObjectIdentifier(Int.self):
            self = .integer
        case ObjectIdentifier(Bool.self):
            self = .bool
        case ObjectIdentifier(Double.self):
            self = .float
        default:
            return nil
        }
    }

    // Other codecs use the same Python representation in exported signatures.
    init?<T: ~Copyable & ~Escapable>(representing type: T.Type) {
        switch ObjectIdentifier(type) {
        case ObjectIdentifier(Void.self):
            self = .none
        case ObjectIdentifier(UTF8Span.self):
            self = .string
        case ObjectIdentifier(Float.self):
            self = .float
        case ObjectIdentifier(Int8.self), ObjectIdentifier(Int16.self),
             ObjectIdentifier(Int32.self), ObjectIdentifier(Int64.self),
             ObjectIdentifier(Int128.self),
             ObjectIdentifier(UInt.self), ObjectIdentifier(UInt8.self),
             ObjectIdentifier(UInt16.self),
             ObjectIdentifier(UInt32.self), ObjectIdentifier(UInt64.self),
             ObjectIdentifier(UInt128.self):
            self = .integer
        default:
            self.init(native: type)
        }
    }
}
