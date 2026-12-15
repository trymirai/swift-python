//
//  Created by Anton Spivak
//

import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

// MARK: - PythonUnionMacro

struct PythonUnionMacro {
    // A single declared conformance selects a one-way codec. With neither
    // declared, the macro supplies both conformances and their implementations.
    private struct Coding {
        let inferred: Bool
        let encode: Bool
        let decode: Bool

        init(missing protocols: [TypeSyntax]) {
            let names = protocols.compactMap(\.nominalName)
            let needsEncoder = names.contains("Encodable")
            let needsDecoder = names.contains("Decodable")
            inferred = needsEncoder && needsDecoder
            encode = inferred || !needsEncoder
            decode = inferred || !needsDecoder
        }
    }

    private struct Variant {
        let name: String
        let label: String
        let payload: TypeExpansion

        init(_ item: EnumCaseElementSyntax, owner: String) throws {
            guard
                let parameters = item.parameterClause?.parameters,
                parameters.count == 1,
                let parameter = parameters.first
            else {
                throw MacroExpansionErrorMessage(
                    "Each PythonUnion case needs exactly one associated value.",
                )
            }
            name = item.name.trimmedDescription
            label = parameter.firstName
                .map { $0.text == "_" ? "" : "\($0.trimmedDescription): " } ?? ""
            payload = TypeExpansion(parameter.type, owner: owner)
        }
    }

    private static func variants(
        in declaration: EnumDeclSyntax,
        owner: String,
    ) throws -> [Variant] {
        let elements = declaration.memberBlock
            .members
            .compactMap { $0.decl.as(EnumCaseDeclSyntax.self) }
            .flatMap(\.elements)
        guard elements.count > 1 else {
            throw MacroExpansionErrorMessage("PythonUnion requires at least two cases.")
        }

        var seen = Set<String>()
        return try elements.map { element in
            let variant = try Variant(element, owner: owner)
            let type = variant.payload.spelling
            guard seen.insert(type).inserted else {
                throw MacroExpansionErrorMessage(
                    "PythonUnion cannot distinguish two cases of type \(type).",
                )
            }
            return variant
        }
    }
}

// MARK: MemberMacro

extension PythonUnionMacro: MemberMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        providingMembersOf declaration: some DeclGroupSyntax,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws -> [DeclSyntax] {
        guard
            let declaration = declaration.as(EnumDeclSyntax.self),
            declaration.genericParameterClause == nil
        else {
            throw MacroExpansionErrorMessage("PythonUnion requires a concrete Swift enum.")
        }
        // Keep payload type references in the enum's lexical scope.
        let owner = ExportScope(context).owner?.name ?? declaration.name.text
        let variants = try variants(in: declaration, owner: owner)
        let coding = Coding(missing: protocols)
        let metadata = variants.map(\.payload.annotation)
        var members: [DeclSyntax] = ["""
        @_documentation(visibility: internal)
        public static let _pCases: [Python::_ExportFunction.Annotation] = [
            \(raw: metadata.joined(separator: ",\n"))
        ]
        """]
        if coding.decode {
            let decoding = variants.enumerated().map { index, variant in
                let value = "try decoder.decode(\(variant.payload.metatype))"
                return "case \(index): self = .\(variant.name)(\(variant.label)\(value))"
            }
            members.append("""
            public init(from decoder: borrowing Python::Decoder, in context: borrowing Python::Context) throws {
                switch try decoder._pCase(Self.self) {
                \(raw: decoding.joined(separator: "\n"))
                default: throw Python::Failure(.typeError, message: "Invalid PythonUnion case.")
                }
            }
            """)
        }
        if coding.encode {
            let encoding = variants.map { "case let .\($0.name)(value): try encoder.encode(value)" }
            members.append("""
            public borrowing func encode(to encoder: inout Python::Encoder) throws {
                switch self {
                \(raw: encoding.joined(separator: "\n"))
                }
            }
            """)
        }
        return members
    }
}

// MARK: ExtensionMacro

extension PythonUnionMacro: ExtensionMacro {
    static func expansion(
        of attribute: AttributeSyntax,
        attachedTo declaration: some DeclGroupSyntax,
        providingExtensionsOf type: some TypeSyntaxProtocol,
        conformingTo protocols: [TypeSyntax],
        in context: some MacroExpansionContext,
    ) throws -> [ExtensionDeclSyntax] {
        let inherited = Coding(missing: protocols).inferred
            ? "Python::_PUnion, Python::Encodable, Python::Decodable"
            : "Python::_PUnion"
        return [try ExtensionDeclSyntax("extension \(type): \(raw: inherited) {}")]
    }
}
