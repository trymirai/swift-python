//
//  Created by Anton Spivak
//

// MARK: - ExportSchema

// The positional fields below match the records read by _swift_python_runtime.exports.
struct ExportSchema: Sendable {
    struct FunctionID: Sendable {
        let rawValue: Int
    }

    let name: String
    let documentation: String?
    let source: String?
    let functions: [Function]
    let classes: [Class]
    let globals: Globals?
}

// MARK: Encodable

extension ExportSchema: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(name, at: 0)
        try encoder.encode(documentation, at: 1)
        try encoder.encode(source, at: 2)

        try encoder.encode(functions, at: 3)
        try encoder.encode(classes, at: 4)
        try encoder.encode(globals, at: 5)
    }
}

// MARK: ExportSchema.Globals

extension ExportSchema {
    struct Globals: Sendable {
        let id: FunctionID
        let fields: [Field]
    }
}

// MARK: - ExportSchema.Globals + Encodable

extension ExportSchema.Globals: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(id.rawValue, at: 0)
        try encoder.encode(fields, at: 1)
    }
}

// MARK: - ExportSchema.Field

extension ExportSchema {
    struct Field: Sendable {
        let name: String
        let documentation: String?
        let annotation: ResolvedAnnotation
    }
}

// MARK: - ExportSchema.Field + Encodable

extension ExportSchema.Field: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(name, at: 0)
        try encoder.encode(documentation, at: 1)
        try encoder.encode(annotation, at: 2)
    }
}

// MARK: - ExportSchema.Class

extension ExportSchema {
    struct Class: Sendable {
        let key: String
        let superclass: String?
        let name: String
        let documentation: String?

        let initializer: Function?
        let methods: [Function]
        let properties: [Property]
    }
}

// MARK: - ExportSchema.Class + Encodable

extension ExportSchema.Class: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(key, at: 0)
        try encoder.encode(superclass, at: 1)
        try encoder.encode(name, at: 2)
        try encoder.encode(documentation, at: 3)

        try encoder.encode(initializer, at: 4)
        try encoder.encode(methods, at: 5)
        try encoder.encode(properties, at: 6)
    }
}

// MARK: - ExportSchema.Function

extension ExportSchema {
    struct Function: Sendable {
        let name: String
        let documentation: String?
        let isAsync: Bool
        let usesSwiftBinding: Bool
        let hasReceiver: Bool
        let id: FunctionID

        let returnAnnotation: ResolvedAnnotation?
        let parameters: [Parameter]
        let overloads: [Function]
        let generic: Bool

        var shared: Bool {
            !overloads.isEmpty && overloads.allSatisfy { variant in
                variant.generic == generic && parameters.elementsEqual(variant.parameters) {
                    $0.name == $1.name && $0.isUnlabeled == $1.isUnlabeled
                }
            }
        }
    }
}

// MARK: - ExportSchema.Function + Encodable

extension ExportSchema.Function: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(name, at: 0)
        try encoder.encode(documentation, at: 1)
        try encoder.encode(returnAnnotation, at: 2)
        try encoder.encode(isAsync, at: 3)

        try encoder.encode(parameters, at: 4)
        try encoder.encode(usesSwiftBinding, at: 5)
        try encoder.encode(id.rawValue, at: 6)
        try encoder.encode(hasReceiver, at: 7)
        try encoder.encode(overloads, at: 8)
        try encoder.encode(generic, at: 9)
        try encoder.encode(shared, at: 10)
    }
}

// MARK: - ExportSchema.Parameter

extension ExportSchema {
    struct Parameter: Sendable {
        let name: String
        let isUnlabeled: Bool
        let hasDefault: Bool
        let literal: Value?
        let annotation: ResolvedAnnotation?
    }
}

// MARK: - ExportSchema.Parameter + Encodable

extension ExportSchema.Parameter: Encodable {
    func encode(to encoder: inout Encoder) throws {
        let keywordOnly = !isUnlabeled

        try encoder.encode(name, at: 0)
        try encoder.encode(annotation, at: 1)
        try encoder.encode(hasDefault, at: 2)
        try encoder.encode(literal, at: 3)
        try encoder.encode(keywordOnly, at: 4)
    }
}

// MARK: - ExportSchema.Property

extension ExportSchema {
    struct Property: Sendable {
        let name: String
        let documentation: String?

        let getter: Function
        let setter: Function?
    }
}

// MARK: - ExportSchema.Property + Encodable

extension ExportSchema.Property: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(name, at: 0)
        try encoder.encode(documentation, at: 1)
        try encoder.encode(getter, at: 2)
        try encoder.encode(setter, at: 3)
    }
}
