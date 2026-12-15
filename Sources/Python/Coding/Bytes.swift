//
//  Created by Anton Spivak
//

// MARK: - Bytes

/// Encodes contiguous storage as Python bytes without an intermediate Swift array.
public protocol Bytes: Encodable {
    func withBytes<Result: ~Copyable>(_ body: (Span<UInt8>) throws -> Result) rethrows -> Result
}

public extension Bytes {
    func encode(to encoder: inout Encoder) throws {
        try withBytes { try encoder.encodeBytes($0) }
    }
}
