//
//  Created by Anton Spivak
//

// MARK: - _PUnion

/// Compiler support for transparent enums. Static metadata contains no interpreter references.
@_documentation(visibility: internal)
public protocol _PUnion {
    static var _pCases: [_ExportFunction.Annotation] { get }
}

public extension Decoder {
    @_documentation(visibility: internal)
    borrowing func _pCase(_ type: any _PUnion.Type) throws -> Int {
        var match: Int?
        for (index, candidate) in type._pCases.enumerated()
            where try candidate.matcher.accepts(self)
        {
            guard match == nil else {
                throw Failure(.typeError, message: "Ambiguous \(type) value.")
            }
            match = index
        }
        guard let match else {
            throw Failure(.typeError, message: "Expected one of the cases of \(type).")
        }
        return match
    }
}
