//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

// MARK: - PythonExportedModuleMacro

struct PythonExportedModuleMacro {}

// MARK: MemberMacro

extension PythonExportedModuleMacro: MemberMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        try ExportScope(context).validate()

        guard let type = declaration.exportTypeDeclaration else {
            throw MacroExpansionErrorMessage(
                "PythonExportedModule requires an enum, struct, actor or class.",
            )
        }

        guard type.genericParameterClause == nil else {
            throw MacroExpansionErrorMessage(
                "PythonExportedModule requires a concrete, non-generic type.",
            )
        }

        guard let name = attribute.argument() else {
            throw MacroExpansionErrorMessage("PythonExportedModule requires a module name.")
        }

        func metadata(_ member: String, type: String, value: String) -> DeclSyntax {
            """
            @_documentation(visibility: internal)
            public nonisolated static var \(raw: member): \(raw: type) { \(raw: value) }
            """
        }

        var members = [
            metadata("_pModuleName", type: "Swift::String", value: name),
            metadata(
                "_pModuleDocumentation",
                type: "Swift::String?",
                value: attribute.documentationSource,
            ),
            metadata(
                "_pModuleSource",
                type: "Swift::String?",
                value: attribute.argument(named: "source") ?? "nil",
            ),
        ]

        if let construction = construction(for: declaration) {
            members.append("""
            @_documentation(visibility: internal)
            public nonisolated static func _pMakeModule(
                in context: borrowing Python::Context
            ) throws -> Self {
                \(raw: construction)
            }
            """)
        }
        return members
    }
}

private extension PythonExportedModuleMacro {
    static func construction(for declaration: some DeclGroupSyntax) -> String? {
        let isFinalClass = declaration.is(ClassDeclSyntax.self)
            && declaration.modifiers.contains { $0.name.text == "final" }
        guard declaration.is(StructDeclSyntax.self) || isFinalClass else {
            return nil
        }

        let members = declaration.memberBlock.members
        let initializers = members.compactMap { $0.decl.as(InitializerDeclSyntax.self) }
        guard !initializers.isEmpty else {
            // Instance exports can live entirely in extensions.
            return members.contains(where: requiresInitialValue) ? nil : "Self()"
        }

        // Prefer init(in:) over init() regardless of declaration order.
        var fallback: String?
        for initializer in initializers {
            let signature = initializer.signature
            guard
                initializer.optionalMark == nil,
                signature.effectSpecifiers?.asyncSpecifier == nil
            else {
                continue
            }

            let prefix = signature.effectSpecifiers?.throwsClause == nil ? "" : "try "
            let parameters = signature.parameterClause.parameters
            if parameters.isEmpty {
                fallback = prefix + "Self()"
            } else if let argument = contextArgument(for: parameters) {
                return prefix + "Self(in: \(argument))"
            }
        }
        return fallback
    }

    static func contextArgument(for parameters: FunctionParameterListSyntax) -> String? {
        guard
            parameters.count == 1,
            let parameter = parameters.first,
            parameter.firstName.text == "in"
        else {
            return nil
        }

        let type = parameter.type
        let base = type.as(AttributedTypeSyntax.self)?.baseType ?? type
        guard ["Context", "Python::Context", "Python.Context"].contains(base.trimmedDescription)
        else {
            return nil
        }
        return type.trimmedDescription.hasPrefix("borrowing ") ? "context" : "copy context"
    }

    static func requiresInitialValue(_ member: MemberBlockItemSyntax) -> Bool {
        guard
            let field = member.decl.as(VariableDeclSyntax.self),
            !field.modifiers.declaresStaticMember
        else {
            return false
        }
        return field.bindings.contains { $0.initializer == nil && $0.accessorBlock == nil }
    }
}

// MARK: ExtensionMacro

extension PythonExportedModuleMacro: ExtensionMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws -> [ExtensionDeclSyntax] {
        guard !protocols.isEmpty else {
            return []
        }
        return [try ExtensionDeclSyntax("extension \(type): Python::ModuleHost {}")]
    }
}
