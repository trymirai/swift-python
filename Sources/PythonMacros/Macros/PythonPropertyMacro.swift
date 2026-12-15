//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

// MARK: - PythonPropertyMacro

struct PythonPropertyMacro: PeerMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        providingPeersOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        let property = try PropertyDeclaration(declaration, in: context)

        if property.owner.isImportedClass {
            return try importedPeers(of: property, attribute: attribute)
        }
        if property.owner.isModule || property.isStatic {
            return try valuePeers(of: property, attribute: attribute, in: context)
        }

        let usesStorage = PropertyDeclaration.usesPStorage(property.variable)
        if usesStorage, !property.owner.isExtension {
            return try storedPeers(of: property, attribute: attribute, in: context)
        }

        // A read-only extension member can belong to either a module or a class.
        let setter = try property.projectedSetter(for: attribute)
        if property.owner.isExtension, setter == nil {
            return try valuePeers(of: property, attribute: attribute, in: context)
        }
        guard !usesStorage else {
            throw MacroExpansionErrorMessage("Declare Python-stored properties in the class body.")
        }
        return try projectedPeers(of: property, setter: setter, attribute: attribute, in: context)
    }

    private static func valuePeers(
        of property: PropertyDeclaration,
        attribute: AttributeSyntax,
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        guard
            attribute.argument(named: "access") != ".readWrite",
            attribute.argument(named: "isReadOnly") != "false"
        else {
            throw MacroExpansionErrorMessage("Module globals have no Swift setter.")
        }

        let accessors = try property.synchronousAccessors()
        let prefix = accessors.contains { $0.effectSpecifiers?.throwsClause != nil } ? "try " : ""
        let owner = property.owner.name
        let receiver = property.isStatic ? owner : "$0"

        let definition = """
        collector.addValue(
            \(owner).self, name: \(property.pythonNameSource),
            documentation: \(attribute.documentationSource),
            annotation: \(property.projectedAnnotationSource),
            getter: { Python::_ExportFunction.projected(\(prefix)\(receiver).\(property.swiftSpelling)) })
        """
        return [registration(for: property, definition: definition, in: context)]
    }

    private static func importedPeers(
        of property: PropertyDeclaration,
        attribute: AttributeSyntax,
    ) throws -> [DeclSyntax] {
        let type = try property.importedTypeSource()
        guard try property.readOnlySource(for: attribute) == "false" else {
            return []
        }

        let name = property.pythonNameSource
        let setterBody = if property.isStatic {
            "try Self._pSetClassProperty(newValue, forKey: \(name))"
        } else {
            "try self._pSetInstanceProperty(newValue, forKey: \(name))"
        }
        return writeMethods(for: property, type: type, setterBody: setterBody)
    }

    private static func projectedPeers(
        of property: PropertyDeclaration,
        setter: String?,
        attribute: AttributeSyntax,
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        let name = property.pythonNameSource
        let documentation = attribute.documentationSource
        let annotation = property.projectedAnnotationSource
        let readOnly = try property.readOnlySource(for: attribute)

        let definition = """
        collector.addProperty(
            \(property.owner.name).self, name: \(name), documentation: \(documentation),
            annotation: \(annotation), isReadOnly: \(readOnly),
            getter: { instance, _, encoder in
                try encoder.encode(instance.\(property.swiftSpelling))
            },
            setter: \(setter ?? "nil"))
        """
        return [registration(for: property, definition: definition, in: context)]
    }

    private static func storedPeers(
        of property: PropertyDeclaration,
        attribute: AttributeSyntax,
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        let (type, field) = try property.storageSource()
        let writers = writeMethods(
            for: property,
            type: type.spelling,
            setterBody: "try self._pSetProperty(newValue, for: \(field))",
        )

        if property.isPrivate {
            return writers
        }

        let name = property.pythonNameSource
        let documentation = attribute.documentationSource
        let readOnly = try property.readOnlySource(for: attribute)

        let definition = """
        collector.addStoredProperty(
            \(property.owner.name).self, name: \(name), property: \(field),
            documentation: \(documentation),
            annotation: \(type.annotation), isReadOnly: \(readOnly))
        """
        return writers + [registration(for: property, definition: definition, in: context)]
    }

    private static func registration(
        for property: PropertyDeclaration,
        definition: String,
        in context: some MacroExpansionContext,
    ) -> DeclSyntax {
        ExportRegistration(name: property.name, definition: definition, in: context).declaration
    }

    private static func writeMethods(
        for property: PropertyDeclaration,
        type: String,
        setterBody: String,
    ) -> [DeclSyntax] {
        let accessPrefix = property.access.map { $0 + " " } ?? ""
        let prefix = accessPrefix + (property.isStatic ? "static " : "")
        let setterName = property.swiftSetterName

        let setter = DeclSyntax(stringLiteral: """
        \(prefix)func \(setterName)(_ newValue: borrowing \(type)) throws {
            \(setterBody)
        }
        """)

        let updater = DeclSyntax(stringLiteral: """
        \(prefix)func \(setterName)(_ transform: (\(type)) throws -> \(type)) throws {
            let current = try self.\(property.swiftSpelling)
            let newValue = try transform(current)
            try self.\(setterName)(newValue)
        }
        """)

        return [setter, updater]
    }
}

private extension PropertyDeclaration {
    var isStatic: Bool {
        variable.modifiers.declaresStaticMember
    }

    var isPrivate: Bool {
        access == "private" || access == "fileprivate"
    }

    private var hasPrivateSetter: Bool {
        variable.modifiers.contains { modifier in
            modifier.detail?.detail.text == "set"
                && ["private", "fileprivate"].contains(modifier.name.text)
        }
    }

    // Exports can evaluate an expression at runtime. Imports need a literal to
    // decide whether the macro emits a writer.
    func readOnlySource(for attribute: AttributeSyntax) throws -> String {
        if let legacy = attribute.argument(named: "isReadOnly") {
            if owner.isImportedClass, legacy != "true", legacy != "false" {
                throw MacroExpansionErrorMessage(
                    "Use a boolean literal for an imported property's isReadOnly.",
                )
            }
            return legacy
        }

        switch attribute.argument(named: "access") {
        case nil, ".inferred":
            return owner.isImportedClass ? "true" : "false"
        case ".readOnly":
            return "true"
        case ".readWrite":
            return "false"
        default:
            throw MacroExpansionErrorMessage(
                "Use .inferred, .readOnly, or .readWrite for property access.",
            )
        }
    }

    func getterBody() throws -> String {
        guard owner.isImportedClass else {
            let field = try storageSource().field
            return "try self._pGetProperty(\(field))"
        }

        _ = try importedTypeSource()
        let name = pythonNameSource
        if isStatic {
            return "try Self._pGetClassProperty(\(name))"
        }
        return "try self { try $0.value(forAttribute: \(name)).decode() }"
    }

    func projectedSetter(for attribute: AttributeSyntax) throws -> String? {
        guard try canProjectSetter() else {
            if attribute.argument(named: "access") == ".readWrite" {
                throw MacroExpansionErrorMessage(
                    "A read-write export requires a visible Swift setter.",
                )
            }
            return nil
        }

        return "{ instance, decoder, _ in instance.\(swiftSpelling) = try decoder.decode() }"
    }

    private func canProjectSetter() throws -> Bool {
        let accessors = try synchronousAccessors()
        guard variable.bindingSpecifier.text != "let", !hasPrivateSetter else {
            return false
        }

        return accessors.contains {
            ["set", "willSet", "didSet", "_modify"].contains($0.accessorSpecifier.text)
        }
    }
}

// MARK: - PythonPropertyGetterMacro

struct PythonPropertyGetterMacro: AccessorMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        providingAccessorsOf declaration: some DeclSyntaxProtocol,
        in context: some MacroExpansionContext,
    ) throws -> [AccessorDeclSyntax] {
        let property = try PropertyDeclaration(declaration, in: context)

        let body = try property.getterBody()
        return [AccessorDeclSyntax(stringLiteral: """
        get throws {
            \(body)
        }
        """)]
    }
}
