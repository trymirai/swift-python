//
//  Created by Anton Spivak
//

// The macro passes the concrete Swift type to overload resolution. No enum
// conformance or copy of the case list is needed on the calling side.
public extension Decoder {
    @_documentation(visibility: internal)
    borrowing func decode<T: RawRepresentable & CaseIterable>(_ type: T.Type) throws -> T
        where T.RawValue == String
    {
        let raw = try string()
        guard let value = T(rawValue: raw) else {
            throw Failure(.valueError, message: "Invalid \(T.self) value '\(raw)'.")
        }
        return value
    }

    @_documentation(visibility: internal)
    borrowing func decode<T: RawRepresentable & CaseIterable>(_ type: T?.Type) throws -> T?
        where T.RawValue == String
    {
        isNone ? nil : try decode(T.self)
    }
}

public extension Encoder {
    @_documentation(visibility: internal)
    mutating func encode<T: RawRepresentable & CaseIterable>(_ value: borrowing T) throws
        where T.RawValue == String
    {
        try encode(value.rawValue)
    }

    @_documentation(visibility: internal)
    mutating func encode<T: RawRepresentable & CaseIterable>(_ value: T?) throws
        where T.RawValue == String
    {
        try encode(_ExportFunction.projected(value))
    }
}

public extension Arguments {
    @_documentation(visibility: internal)
    borrowing func withArgument<T: RawRepresentable & CaseIterable, Result: ~Copyable>(
        _ type: T.Type,
        parameter: Int,
        default makeDefault: (() throws -> T)? = nil,
        _ body: (consuming T) throws -> Result,
    ) throws -> Result where T.RawValue == String {
        let index = try position(parameter)
        if let makeDefault, try isMissing(index) {
            return try body(makeDefault())
        }
        let decoder = unsafe try Decoder(element(index), in: self)
        return try body(decoder.decode(type))
    }

    @_documentation(visibility: internal)
    borrowing func prepare<T: RawRepresentable & CaseIterable>(
        _ type: T.Type,
        parameter: Int,
        default makeDefault: (() throws -> T)? = nil,
    ) throws -> some _PArgument<T> & ~Copyable where T.RawValue == String {
        Arguments.PreparedValue<T> {
            try withArgument(type, parameter: parameter, default: makeDefault) { $0 }
        }
    }

    @_documentation(visibility: internal)
    borrowing func withArgument<T: RawRepresentable & CaseIterable, Result: ~Copyable>(
        _ type: T?.Type,
        parameter: Int,
        default makeDefault: (() throws -> T?)? = nil,
        _ body: (consuming T?) throws -> Result,
    ) throws -> Result where T.RawValue == String {
        let index = try position(parameter)
        if let makeDefault, try isMissing(index) {
            return try body(makeDefault())
        }
        let decoder = unsafe try Decoder(element(index), in: self)
        return try body(decoder.decode(type))
    }

    @_documentation(visibility: internal)
    borrowing func prepare<T: RawRepresentable & CaseIterable>(
        _ type: T?.Type,
        parameter: Int,
        default makeDefault: (() throws -> T?)? = nil,
    ) throws -> some _PArgument<T?> & ~Copyable where T.RawValue == String {
        Arguments.PreparedValue<T?> {
            try withArgument(type, parameter: parameter, default: makeDefault) { $0 }
        }
    }
}

public extension _ExportFunction {
    @_documentation(visibility: internal)
    static func projected<T: Encodable & ~Copyable>(_ value: consuming T) -> T {
        consume value
    }

    @_documentation(visibility: internal)
    static func projected<T: RawRepresentable & CaseIterable>(_ value: borrowing T) -> String
        where T.RawValue == String
    {
        value.rawValue
    }

    @_documentation(visibility: internal)
    static func projected<T: RawRepresentable & CaseIterable>(_ value: T?) -> String?
        where T.RawValue == String
    {
        value?.rawValue
    }

    @_documentation(visibility: internal)
    static func makeOperation<T: RawRepresentable & CaseIterable & Sendable>(
        _ body: @escaping @Sendable () async throws -> T,
    ) -> AsyncOperation where T.RawValue == String {
        { try await body().rawValue }
    }

    @_documentation(visibility: internal)
    static func makeOperation<T: RawRepresentable & CaseIterable & Sendable>(
        _ body: @escaping @Sendable () async throws -> T?,
    ) -> AsyncOperation where T.RawValue == String {
        { try await body()?.rawValue }
    }
}
