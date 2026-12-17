//
//  Created by Anton Spivak
//

/// The text captured in memory during one execution.
/// With explicit standard IO both strings are empty.
public struct Output: Sendable {
    public let stdout: String
    public let stderr: String

    public enum Stream: String, Sendable {
        case stdout
        case stderr
    }

    typealias Handler = @Sendable (Stream, String) -> Void

    static let empty: Output = .init(stdout: "", stderr: "")
}
