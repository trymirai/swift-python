//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxBuilder

// MARK: - ConcreteTypeRewriter

/// Export providers live outside the method's generic scope. Only unqualified
/// type identifiers can refer to the method's type parameter.
final class ConcreteTypeRewriter: SyntaxRewriter {
    let owner: String
    let parameter: String?
    private(set) var substitutedParameter = false

    init(owner: String, parameter: String? = nil) {
        self.owner = owner
        self.parameter = parameter
    }

    override func visit(_ node: IdentifierTypeSyntax) -> TypeSyntax {
        if node.simpleName == "Self" {
            return TypeSyntax(stringLiteral: owner)
        }
        if let parameter, node.simpleName == parameter {
            substitutedParameter = true
            return "Python::Reference"
        }
        return super.visit(node)
    }

    override func visit(_ node: DeclReferenceExprSyntax) -> ExprSyntax {
        node.baseName.text == "Self" ? ExprSyntax(stringLiteral: owner) : super.visit(node)
    }
}

extension ExprSyntax {
    func concreteSpelling(owner: String) -> String {
        ConcreteTypeRewriter(owner: owner).rewrite(self).trimmedDescription
    }
}
