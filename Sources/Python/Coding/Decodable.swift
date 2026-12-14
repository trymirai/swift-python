//
//  Created by Anton Spivak
//

// MARK: - Decodable

/// A Swift value that can be decoded from a Python object.
public protocol Decodable: ~Copyable {
    /// Nested values receive the same execution scope as the top-level value.
    init(from decoder: borrowing Decoder, in context: borrowing Context) throws
}

extension Decodable where Self: ~Copyable {
    // Class conformances delegate here to reuse the instance held by the Python wrapper.
    init(existing value: consuming Self) {
        self = value
    }
}
