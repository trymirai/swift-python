//
//  Created by Anton Spivak
//

// MARK: - ExportPlan

struct ExportPlan: Sendable {
    typealias Function = ModuleDefinition.Function

    struct Bindings: Sendable {
        typealias Name = (module: String, name: String)

        struct Alias: Sendable {
            let type: ObjectIdentifier
            let name: Name
        }

        private(set) var classes: [String: Name] = [:]
        private(set) var aliases: [String: Alias] = [:]
    }

    let bindings: Bindings
    let schema: [ExportSchema]

    // Python sends one index per call, including overloaded declarations.
    enum Entry: Sendable {
        case single(Function.Body)
        case overloads([Overload], shared: Bool)
    }

    let dispatch: [Entry]

    init(_ modules: [ModuleDefinition]) throws {
        let bindings = try Bindings(modules)
        var functions = [Entry]()
        self.schema = try Self.build(modules, bindings: bindings) { functions.append($0) }
        self.bindings = bindings
        self.dispatch = functions
    }

    static func schema(for modules: [ModuleDefinition]) throws -> [ExportSchema] {
        try build(modules, bindings: Bindings(modules), record: nil)
    }

    // Both consumers allocate the same IDs in declaration order. Only an installation
    // builds the dispatch table, including overload matchers and global initializers.
    private static func build(
        _ modules: [ModuleDefinition],
        bindings: Bindings,
        record: ((Entry) -> Void)?,
    ) throws -> [ExportSchema] {
        var index = 0
        func nextID() -> ExportSchema.FunctionID {
            defer { index += 1 }
            return .init(rawValue: index)
        }

        func addFunction(_ function: Function) throws -> ExportSchema.Function {
            let signature = try ExportSchema.Function(function, id: nextID(), bindings: bindings)
            record?(.single(function.body))
            return signature
        }

        func overload(_ variants: [Function]) throws -> ExportSchema.Function {
            let first = variants[0]
            guard variants.count > 1 else {
                return try addFunction(first)
            }
            guard variants.allSatisfy({ variant in
                variant.usesSwiftBinding
                    && variant.hasReceiver == first.hasReceiver
                    && variant.isAsync == first.isAsync
            }) else {
                throw Failure.binding(
                    "Overloads of '\(first.name)' must agree on receiver and async behavior.",
                )
            }
            let records = try variants.map(addFunction)
            let signature = try ExportSchema.Function(
                first,
                id: nextID(),
                bindings: bindings,
                overloads: records,
            )
            record?(.overloads(variants.map(Overload.init), shared: signature.shared))
            return signature
        }

        func grouped(_ members: [Function]) throws -> [ExportSchema.Function] {
            let groups = Dictionary(grouping: members, by: \.name)
            return try groups.sorted { $0.key < $1.key }.map { try overload($0.value) }
        }

        func addClass(_ type: ModuleDefinition.Class) throws -> ExportSchema.Class {
            try ExportSchema.Class(
                key: type.key,
                superclass: type.superclass.map { String(reflecting: $0) },
                name: type.name,
                documentation: type.documentation,
                initializer: type.initializers.isEmpty ? nil : overload(type.initializers),
                methods: grouped(type.methods),
                properties: type.properties.map { property in
                    try ExportSchema.Property(
                        name: property.name,
                        documentation: property.documentation,
                        getter: addFunction(property.getter),
                        setter: property.setter.map(addFunction),
                    )
                },
            )
        }

        func addGlobals(_ globals: ModuleDefinition.Globals) throws -> ExportSchema.Globals {
            let fields = try globals.fields.map { field in
                try ExportSchema.Field(
                    name: field.name,
                    documentation: field.documentation,
                    annotation: field.annotation.resolved(in: bindings),
                )
            }
            let id = nextID()
            record?(.single(globals.makeInitializer().body))
            return ExportSchema.Globals(id: id, fields: fields)
        }

        return try modules.map { module in
            try ExportSchema(
                name: module.name,
                documentation: module.documentation,
                source: module.source,
                functions: grouped(module.functions),
                classes: module.classes.map(addClass),
                globals: module.globals.map(addGlobals),
            )
        }
    }
}

extension ExportPlan.Bindings {
    // A signature can refer to a class declared in a later module.
    init(_ modules: [ModuleDefinition]) throws {
        for module in modules {
            for alias in module.aliases {
                guard aliases[alias.path] == nil else {
                    throw Failure.binding("Ambiguous Swift typealias '\(alias.path)'.")
                }
                aliases[alias.path] = .init(type: alias.type, name: (module.name, alias.name))
            }
            for type in module.classes {
                guard classes[type.key] == nil else {
                    throw Failure.duplicateClass()
                }
                classes[type.key] = (module.name, type.name)
            }
        }
    }
}

extension ExportSchema.Function {
    init(
        _ function: ModuleDefinition.Function,
        id: ExportSchema.FunctionID,
        bindings: ExportPlan.Bindings,
        overloads: [ExportSchema.Function] = [],
    ) throws {
        self.name = function.name
        self.documentation = function.documentation
        self.isAsync = function.isAsync
        self.usesSwiftBinding = function.usesSwiftBinding
        self.hasReceiver = function.hasReceiver
        self.id = id
        if case .typeParameter? = function.returnAnnotation?.expression {
            self.generic = true
        } else {
            self.generic = false
        }
        self.parameters = try function.parameters.compactMap { parameter in
            try ExportSchema.Parameter(parameter, bindings: bindings)
        }
        self.returnAnnotation = try function.returnAnnotation?.resolved(in: bindings)
        self.overloads = overloads
    }
}

extension ExportSchema.Parameter {
    init?(
        _ parameter: ModuleDefinition.Function.Parameter,
        bindings: ExportPlan.Bindings,
    ) throws {
        // Swift supplies injected arguments. Python never sees them in the signature.
        guard !parameter.isInjected else {
            return nil
        }
        self.name = parameter.name
        self.isUnlabeled = parameter.isUnlabeled
        self.hasDefault = !parameter.defaultValue.isRequired
        self.literal = parameter.defaultValue.literal
        self.annotation = try parameter.annotation?.resolved(in: bindings)
    }
}

// MARK: - ExportPlan.Overload

extension ExportPlan {
    struct Overload: Sendable {
        let name: String
        let body: Function.Body
        let parameters: [(matcher: ArgumentMatcher, required: Bool)]

        init(_ function: Function) {
            name = function.name
            body = function.body
            parameters = function.parameters.compactMap { parameter in
                guard !parameter.isInjected else {
                    return nil
                }
                return (parameter.annotation?.matcher ?? .opaque, parameter.defaultValue.isRequired)
            }
        }
    }
}
