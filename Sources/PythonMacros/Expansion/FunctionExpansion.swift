//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

// MARK: - FunctionExpansion

struct FunctionExpansion {
    let declaration: FunctionDeclSyntax
    let owner: ExportScope.Owner

    func source(
        attribute: AttributeSyntax,
        isInstanceMethod: Bool = false,
    ) throws -> String {
        let name = attribute.nameSource(default: declaration.name.text)
        let documentation = attribute.documentationSource

        let signature = try FunctionSignature(
            declaration,
            owner: owner.name,
            hasReceiver: isInstanceMethod,
        )
        let parameters = signature.parameters
        let metadata = (isInstanceMethod ? [".receiver"] : []) + parameters.map(\.metadataSource)

        let isAsynchronous = requiresAwait
        let receiver = isInstanceMethod ? "__self" : owner.name
        let receiverBinding = isInstanceMethod
            ? "let __self = try arguments.receiver(as: \(owner.name).self)"
            : ""

        let invocation = invocationSource(
            receiver: receiver,
            parameters: parameters,
            isAsynchronous: isAsynchronous,
        )
        let body = callBody(
            invoking: invocation,
            returning: signature.result.spelling,
            receiverBinding: receiverBinding,
            parameters: parameters,
            isAsynchronous: isAsynchronous,
        )

        return """
        Python::_ExportFunction(
            \(name), documentation: \(documentation),
            parameters: [\(metadata.joined(separator: ", "))],
            returning: \(signature.result.annotation), \(body))
        """
    }

    private var requiresAwait: Bool {
        let modifiers = declaration.modifiers
        let isInstanceActorMethod = owner.isActor && !modifiers.declaresStaticMember
        let isNonisolated = modifiers.contains { $0.name.text == "nonisolated" }
        let isIsolated = !isNonisolated && (isInstanceActorMethod || owner.isMainActorIsolated)

        return declaration.signature.effectSpecifiers?.asyncSpecifier != nil
            || isIsolated
            || declaration.attributes.attribute(named: "MainActor") != nil
    }

    private func invocationSource(
        receiver: String,
        parameters: [ParameterExpansion],
        isAsynchronous: Bool,
    ) -> String {
        let isThrowing = declaration.signature.effectSpecifiers?.throwsClause != nil
        let prefix = (isThrowing ? "try " : "") + (isAsynchronous ? "await " : "")
        let arguments = parameters.map(\.argumentSource).joined(separator: ", ")

        return "\(prefix)\(receiver).\(declaration.name.trimmedDescription)(\(arguments))"
    }

    private func callBody(
        invoking invocation: String,
        returning returnType: String,
        receiverBinding: String,
        parameters: [ParameterExpansion],
        isAsynchronous: Bool,
    ) -> String {
        var expression: String = if isAsynchronous {
            """
            return Python::_ExportFunction.makeOperation {
                let result: \(returnType) = \(invocation)
                return result
            }
            """
        } else {
            "return \(invocation)"
        }

        // The outermost closure binds the first Swift parameter.
        for parameter in parameters.reversed() {
            expression = parameter.wrapping(expression, isAsynchronous: isAsynchronous)
        }

        if isAsynchronous {
            return """
            start: { arguments, _ in
                \(receiverBinding)
                \(expression)
            }
            """
        }

        // Prepare arguments first because borrowing a buffer prevents Python reentry.
        let preparation = parameters.map(\.preparationSource).joined(separator: "\n")
        return """
        call: { arguments, _, encoder in
            let result: \(returnType) = try { () throws -> \(returnType) in
                \(receiverBinding)
                \(preparation)
                \(expression)
            }()
            try encoder.encode(result)
        }
        """
    }
}
