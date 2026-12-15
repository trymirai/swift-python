//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxMacros

struct ParameterExpansion {
    private let index: Int
    private let bindingArguments: String

    let metadataSource: String
    let argumentSource: String

    init(
        _ parameter: FunctionParameterSyntax,
        index: Int,
        owner: String,
        hasReceiver: Bool,
        type: TypeExpansion,
    ) throws {
        let isMutableSpan = try Self.requiresMutableSpan(parameter)
        self.index = index

        let defaultValueSource = parameter
            .defaultValue
            .map { ", default: { \($0.value.concreteSpelling(owner: owner)) }" } ?? ""
        let parameterIndex = index + (hasReceiver ? 1 : 0)
        bindingArguments = "\(type.metatype), parameter: \(parameterIndex)\(defaultValueSource)"

        let isUnlabeled = parameter.firstName.text == "_"
        let name = Self.pythonName(of: parameter, index: index)

        metadataSource = """
        .init(\(String(reflecting: name)), as: \(type.annotation),
              hasDefaultValue: \(parameter.defaultValue != nil), isUnlabeled: \(isUnlabeled))
        """

        let label = isUnlabeled ? "" : "\(parameter.firstName.trimmedDescription): "
        argumentSource = "\(label)\(isMutableSpan ? "&" : "")__value\(index)"
    }

    var preparationSource: String {
        """
        var __argument\(index) = try arguments.prepare(\(bindingArguments))
        try __argument\(index).validate()
        """
    }

    func wrapping(_ expression: String, isAsynchronous: Bool) -> String {
        let projection = if isAsynchronous {
            "arguments.withArgument(\(bindingArguments))"
        } else {
            "__argument\(index).withValue"
        }
        return """
        return try \(projection) { __value\(index) in
            \(expression)
        }
        """
    }

    private static func pythonName(of parameter: FunctionParameterSyntax, index: Int) -> String {
        // Unlabeled Swift arguments still need a name for Python keyword calls.
        let label = parameter.firstName
        let token = label.text == "_" ? parameter.secondName ?? label : label
        let name = token.identifier?.name ?? token.text
        return name == "_" ? "arg\(index)" : name
    }

    private static func requiresMutableSpan(_ parameter: FunctionParameterSyntax) throws -> Bool {
        let ownership = parameter.type.ownership
        let isMutableSpan = ownership == .inout && parameter.type.withoutOwnership.nominalName == "MutableSpan"
        guard
            parameter.ellipsis == nil,
            ownership != .consuming,
            ownership != .inout || isMutableSpan
        else {
            throw MacroExpansionErrorMessage(
                "Python parameters do not support variadics, consuming or general inout arguments.",
            )
        }
        return isMutableSpan
    }
}
