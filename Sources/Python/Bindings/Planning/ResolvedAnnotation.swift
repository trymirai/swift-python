//
//  Created by Anton Spivak
//

// MARK: - ResolvedAnnotation

struct ResolvedAnnotation: Encodable, Sendable {
    let text: String
    let imports: [(module: String, name: String)]

    init(text: String, imports: [(module: String, name: String)] = []) {
        self.text = text
        self.imports = imports
    }

    init(_ binding: ExportPlan.Bindings.Name) {
        self.init(text: "\(binding.module).\(binding.name)", imports: [binding])
    }

    static func literal(_ values: [String]) -> Self {
        guard !values.isEmpty else {
            return .init(text: "typing.Never", imports: [("typing", "Never")])
        }
        let strings = values.map { value in
            var result = "'"
            for scalar in value.unicodeScalars {
                switch scalar {
                case "'", "\\":
                    result += "\\" + String(scalar)
                case _ where scalar.value < 32 || scalar.value == 127:
                    let hex = String(scalar.value, radix: 16)
                    result += "\\x" + (hex.count == 1 ? "0" : "") + hex
                default:
                    result.unicodeScalars.append(scalar)
                }
            }
            return result + "'"
        }
        return .init(
            text: "typing.Literal[" + strings.joined(separator: ", ") + "]",
            imports: [("typing", "Literal")],
        )
    }

    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(text, at: 0)
        try encoder.encode(imports.map { [$0.module, $0.name] }, at: 1)
    }
}

extension _ExportFunction.Annotation {
    func resolved(in bindings: ExportPlan.Bindings) throws -> ResolvedAnnotation {
        let alias = aliasPath.flatMap { bindings.aliases[$0] }
        return try resolved(in: bindings, alias: alias)
    }

    // A declaration such as [UserID]? names the element, while an alias for
    // [Int] names the collection. Only the matching metatype takes the name.
    private func resolved(
        in bindings: ExportPlan.Bindings,
        alias: ExportPlan.Bindings.Alias?,
    ) throws -> ResolvedAnnotation {
        let result: ResolvedAnnotation
        switch expression {
        case .typeParameter:
            result = .init(text: Self.typeParameterName)
        case let .text(text, imports):
            result = .init(text: text, imports: imports)
        case let .exported(key):
            guard let binding = bindings.classes[key] else {
                throw Failure.unregisteredClass()
            }
            result = .init(binding)
        case let .wrapped(element, prefix, suffix):
            let child = try element.resolved(in: bindings, alias: alias)
            result = .init(text: prefix + child.text + suffix, imports: child.imports)
        case let .union(variants):
            result = try resolveUnion(variants, in: bindings)
        }

        // Even a named union must validate all of its payloads.
        if let alias, alias.type == typeID {
            return .init(alias.name)
        }
        return result
    }

    private func resolveUnion(
        _ variants: [Self],
        in bindings: ExportPlan.Bindings,
    ) throws -> ResolvedAnnotation {
        if case let .union(kinds) = matcher {
            try ArgumentMatcher.validate(kinds)
            let choices = variants.compactMap { variant -> [String]? in
                guard case let .choices(values) = variant.matcher else {
                    return nil
                }
                if let path = variant.aliasPath, bindings.aliases[path]?.type == variant.typeID {
                    return nil
                }
                return values
            }
            if choices.count == variants.count {
                return .literal(choices.flatMap { $0 })
            }
        }

        let resolved = try variants.map { try $0.resolved(in: bindings) }
        return .init(
            text: resolved.map(\.text).joined(separator: " | "),
            imports: resolved.flatMap(\.imports),
        )
    }
}

// MARK: - _ExportFunction.Annotation + Encodable

extension _ExportFunction.Annotation: Encodable {
    public func encode(to encoder: inout Encoder) throws {
        // A client can also encode a standalone annotation outside a module plan.
        guard aliasPath == nil, case let .text(text, imports) = expression else {
            let registry = try Interpreter.Storage.requireCurrent().requireClassRegistry()
            return try resolved(in: registry.bindings).encode(to: &encoder)
        }

        try ResolvedAnnotation(text: text, imports: imports).encode(to: &encoder)
    }
}
