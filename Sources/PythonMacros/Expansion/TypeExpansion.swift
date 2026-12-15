//
//  Created by Anton Spivak
//

import SwiftSyntax

// MARK: - TypeExpansion

/// Build the Swift metatype and the Python annotation from the same syntax.
struct TypeExpansion {
    enum Kind {
        case concrete(alias: String?)
        case typeForm
        case typeParameter
    }

    let spelling: String
    let kind: Kind

    var metatype: String {
        "(\(spelling)).self"
    }

    var annotation: String {
        let constructor = "Python::_ExportFunction.Annotation"
        switch kind {
        case let .concrete(alias):
            let value = "\(constructor)(\(metatype))"
            guard let alias else {
                return value
            }
            return "\(value).referring(to: \(String(reflecting: alias)))"
        case .typeForm:
            // Swift checks the actual specialized metatype, including aliases to TypeForm.
            return "\(constructor).typeForm(\(metatype))"
        case .typeParameter:
            return ".typeParameter"
        }
    }

    static let void: Self = .init(spelling: "Swift::Void", kind: .concrete(alias: nil))
    static let typeParameter: Self = .init(spelling: "Python::Reference", kind: .typeParameter)

    private init(spelling: String, kind: Kind) {
        self.spelling = spelling
        self.kind = kind
    }

    init(_ type: TypeSyntax, owner: String, parameter: String? = nil) {
        let rewriter = ConcreteTypeRewriter(owner: owner, parameter: parameter)
        let concrete = rewriter.visit(type.withoutOwnership)
        spelling = concrete.trimmedDescription
        kind = rewriter
            .substitutedParameter ? .typeForm : .concrete(alias: concrete.aliasPath(owner: owner))
    }
}

// MARK: - TypeSyntax

private extension TypeSyntax {
    func aliasPath(owner: String) -> String? {
        var element = self
        while let wrapped = element.containerElement {
            element = wrapped
        }
        if let member = element.as(MemberTypeSyntax.self), member.genericArgumentClause == nil {
            return element.identifierPath
        }
        guard let name = element.as(IdentifierTypeSyntax.self)?.simpleName else {
            return nil
        }
        return "\(owner).\(name)"
    }

    var containerElement: TypeSyntax? {
        if let optional = self.as(OptionalTypeSyntax.self) {
            return optional.wrappedType
        }
        if let array = self.as(ArrayTypeSyntax.self) {
            return array.element
        }
        if let dictionary = self.as(DictionaryTypeSyntax.self) {
            return dictionary.value
        }
        switch nominalName {
        case "Optional", "Array", "Dictionary":
            return genericArguments?.last?.argument.as(TypeSyntax.self)
        default:
            return nil
        }
    }
}
