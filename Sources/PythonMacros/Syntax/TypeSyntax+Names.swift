//
//  Created by Anton Spivak
//

import SwiftSyntax

extension IdentifierTypeSyntax {
    var simpleName: String? {
        guard moduleSelector == nil, genericArgumentClause == nil else {
            return nil
        }
        return name.identifier?.name ?? name.text
    }
}

extension TypeSyntax {
    // Only identifiers belong to the lookup key. Trivia and backticks can differ
    // between the extension declaring an alias and a reference to it.
    var identifierPath: String {
        tokens(viewMode: .sourceAccurate).map { $0.identifier?.name ?? $0.text }.joined()
    }

    var ownership: Keyword? {
        self.as(AttributedTypeSyntax.self)?.specifiers.lazy.compactMap(\.ownership).first
    }

    var withoutOwnership: TypeSyntax {
        guard var attributed = self.as(AttributedTypeSyntax.self) else {
            return self
        }
        attributed.specifiers = attributed.specifiers.filter { $0.ownership == nil }
        if attributed.specifiers.isEmpty, attributed.attributes.isEmpty {
            return attributed.baseType
        }
        return TypeSyntax(attributed)
    }

    var nominalName: String? {
        self.as(IdentifierTypeSyntax.self)?.name.text ?? self.as(MemberTypeSyntax.self)?.name.text
    }

    var genericArguments: GenericArgumentListSyntax? {
        self.as(IdentifierTypeSyntax.self)?.genericArgumentClause?.arguments
            ?? self.as(MemberTypeSyntax.self)?.genericArgumentClause?.arguments
    }
}

private extension TypeSpecifierListSyntax.Element {
    var ownership: Keyword? {
        guard
            case let .simpleTypeSpecifier(node) = self,
            case let .keyword(keyword) = node.specifier.tokenKind,
            [.borrowing, .consuming, .inout].contains(keyword)
        else {
            return nil
        }
        return keyword
    }
}
