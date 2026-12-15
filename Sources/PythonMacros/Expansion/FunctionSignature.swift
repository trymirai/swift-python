//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxMacros

// MARK: - FunctionSignature

struct FunctionSignature {
    let result: TypeExpansion
    let parameters: [ParameterExpansion]

    init(_ method: FunctionDeclSyntax, owner: String, hasReceiver: Bool) throws {
        let changesReceiver = method.modifiers.contains {
            $0.name.text == "mutating" || $0.name.text == "consuming"
        }
        if changesReceiver {
            throw MacroExpansionErrorMessage("Exported methods must keep their receiver available.")
        }

        let generic = try Self.resultParameter(of: method)
        let signature = method.signature
        var hasTypeForm = false
        parameters = try signature.parameterClause.parameters.enumerated().map { index, input in
            let type = TypeExpansion(input.type, owner: owner, parameter: generic)
            if let generic, case .typeForm = type.kind {
                guard !hasTypeForm, input.suppliesResult(generic) else {
                    throw Self.invalidTypeForm(generic)
                }
                hasTypeForm = true
            }
            return try ParameterExpansion(
                input,
                index: index,
                owner: owner,
                hasReceiver: hasReceiver,
                type: type,
            )
        }

        if let generic {
            guard hasTypeForm else {
                throw Self.invalidTypeForm(generic)
            }
            result = .typeParameter
        } else {
            result = signature.returnClause.map { TypeExpansion($0.type, owner: owner) } ?? .void
        }
    }

    private static func resultParameter(of method: FunctionDeclSyntax) throws -> String? {
        guard let clause = method.genericParameterClause else {
            return nil
        }
        guard
            clause.parameters.count == 1,
            let parameter = clause.parameters.first,
            parameter.inheritedType == nil,
            method.genericWhereClause == nil,
            let result = method.signature.returnClause?.type.as(IdentifierTypeSyntax.self),
            result.simpleName == parameter.name.text
        else {
            throw MacroExpansionErrorMessage(
                "An exported generic function must return its single type parameter.",
            )
        }
        return parameter.name.text
    }

    private static func invalidTypeForm(_ name: String) -> MacroExpansionErrorMessage {
        MacroExpansionErrorMessage("Declare exactly one required TypeForm<\(name)> parameter.")
    }
}

private extension FunctionParameterSyntax {
    func suppliesResult(_ parameter: String) -> Bool {
        guard
            defaultValue == nil,
            let arguments = type.withoutOwnership.genericArguments,
            arguments.count == 1,
            let argument = arguments.first?.argument.as(IdentifierTypeSyntax.self)
        else {
            return false
        }
        return argument.simpleName == parameter
    }
}
