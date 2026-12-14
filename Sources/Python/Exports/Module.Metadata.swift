//
//  Created by Anton Spivak
//

// MARK: - Module.Plan

extension Module {
    struct Plan {
        typealias ClassBindings = [String: (module: String, name: String)]

        let classBindings: ClassBindings
        let metadata: [Metadata]

        // Python sends the index in this table back to ExportDispatcher.
        let functions: [Function]

        init(_ modules: [Module]) throws {
            // A signature can refer to a class declared in a later module.
            let bindings = try Self.bindings(for: modules)
            var functions = [Function]()

            func register(_ function: Function) -> Function.ID {
                let id = Function.ID(rawValue: functions.count)
                functions.append(function)
                return id
            }

            func addFunction(_ function: Function) throws -> Metadata.Function {
                try Metadata.Function(function, id: register(function), bindings: bindings)
            }

            func addProperty(_ property: Module.Class.Property) throws -> Metadata.Property {
                try Metadata.Property(
                    value: property,
                    getter: addFunction(property.getter),
                    setter: property.setter.map(addFunction),
                )
            }

            func addClass(_ type: Module.Class) throws -> Metadata.Class {
                try Metadata.Class(
                    value: type,
                    initializer: type.initializer.map(addFunction),
                    methods: type.methods.map(addFunction),
                    properties: type.properties.map(addProperty),
                )
            }

            func addGlobals(_ globals: Module.Globals) throws -> Metadata.Globals {
                let fields = try globals.fields.map { field in
                    try Metadata.Field(
                        name: field.name,
                        documentation: field.documentation,
                        annotation: field.annotation.resolved(in: bindings),
                    )
                }
                return Metadata.Globals(id: register(globals.makeInitializer()), fields: fields)
            }

            metadata = try modules.map { module in
                try Metadata(
                    module: module,
                    functions: module.functions.map(addFunction),
                    classes: module.classes.map(addClass),
                    globals: module.globals.map(addGlobals),
                )
            }

            self.functions = functions
            self.classBindings = bindings
        }

        private static func bindings(for modules: [Module]) throws -> ClassBindings {
            var bindings = ClassBindings()
            for module in modules {
                for type in module.classes {
                    guard bindings[type.key] == nil else {
                        throw Catalog.duplicateClass()
                    }
                    bindings[type.key] = (module.name, type.name)
                }
            }
            return bindings
        }
    }
}

// MARK: - Module.Metadata

// The positional fields below match the records read by _swift_python_runtime.exports.
extension Module {
    struct Metadata {
        let module: Module

        let functions: [Function]
        let classes: [Class]
        let globals: Globals?
    }
}

// MARK: - Module.Metadata + Encodable

extension Module.Metadata: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(module.name, at: 0)
        try encoder.encode(module.documentation, at: 1)
        try encoder.encode(module.source, at: 2)

        try encoder.encode(functions, at: 3)
        try encoder.encode(classes, at: 4)
        try encoder.encode(globals, at: 5)
    }
}

// MARK: - Module.Metadata.Globals

extension Module.Metadata {
    struct Globals {
        let id: Module.Function.ID
        let fields: [Field]
    }
}

// MARK: - Module.Metadata.Globals + Encodable

extension Module.Metadata.Globals: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(id.rawValue, at: 0)
        try encoder.encode(fields, at: 1)
    }
}

// MARK: - Module.Metadata.Field

extension Module.Metadata {
    struct Field {
        let name: String
        let documentation: String?
        let annotation: _ExportFunction.Annotation
    }
}

// MARK: - Module.Metadata.Field + Encodable

extension Module.Metadata.Field: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(name, at: 0)
        try encoder.encode(documentation, at: 1)
        try encoder.encode(annotation, at: 2)
    }
}

// MARK: - Module.Metadata.Class

extension Module.Metadata {
    struct Class {
        let value: Module.Class

        let initializer: Function?
        let methods: [Function]
        let properties: [Property]
    }
}

// MARK: - Module.Metadata.Class + Encodable

extension Module.Metadata.Class: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(value.key, at: 0)
        try encoder.encode(value.superclass.map { String(reflecting: $0) }, at: 1)
        try encoder.encode(value.name, at: 2)
        try encoder.encode(value.documentation, at: 3)

        try encoder.encode(initializer, at: 4)
        try encoder.encode(methods, at: 5)
        try encoder.encode(properties, at: 6)
    }
}

// MARK: - Module.Metadata.Function

extension Module.Metadata {
    struct Function {
        let value: Module.Function
        let id: Module.Function.ID

        let returnAnnotation: _ExportFunction.Annotation?
        let parameters: [Parameter]

        init(
            _ function: Module.Function,
            id: Module.Function.ID,
            bindings: Module.Plan.ClassBindings,
        ) throws {
            self.value = function
            self.id = id

            self.parameters = try function.parameters.compactMap { parameter in
                try Parameter(parameter, bindings: bindings)
            }
            self.returnAnnotation = try function.returnAnnotation?.resolved(in: bindings)
        }
    }
}

// MARK: - Module.Metadata.Function + Encodable

extension Module.Metadata.Function: Encodable {
    func encode(to encoder: inout Encoder) throws {
        let isAsynchronous = switch value.body {
        case .synchronous:
            false
        case .asynchronous:
            true
        }

        try encoder.encode(value.name, at: 0)
        try encoder.encode(value.documentation, at: 1)
        try encoder.encode(returnAnnotation, at: 2)
        try encoder.encode(isAsynchronous, at: 3)

        try encoder.encode(parameters, at: 4)
        try encoder.encode(value.usesSwiftBinding, at: 5)
        try encoder.encode(id.rawValue, at: 6)
        try encoder.encode(value.hasReceiver, at: 7)
    }
}

// MARK: - Module.Metadata.Parameter

extension Module.Metadata {
    struct Parameter {
        let value: Module.Function.Parameter
        let annotation: _ExportFunction.Annotation?

        init?(_ parameter: Module.Function.Parameter, bindings: Module.Plan.ClassBindings) throws {
            // Swift supplies injected arguments. Python never sees them in the signature.
            guard !parameter.isInjected else {
                return nil
            }
            self.value = parameter
            self.annotation = try parameter.annotation?.resolved(in: bindings)
        }
    }
}

// MARK: - Module.Metadata.Parameter + Encodable

extension Module.Metadata.Parameter: Encodable {
    func encode(to encoder: inout Encoder) throws {
        let keywordOnly = !value.isUnlabeled

        try encoder.encode(value.name, at: 0)
        try encoder.encode(annotation, at: 1)
        try encoder.encode(!value.defaultValue.isRequired, at: 2)
        try encoder.encode(value.defaultValue.literal, at: 3)
        try encoder.encode(keywordOnly, at: 4)
    }
}

// MARK: - Module.Metadata.Property

extension Module.Metadata {
    struct Property {
        let value: Module.Class.Property

        let getter: Function
        let setter: Function?
    }
}

// MARK: - Module.Metadata.Property + Encodable

extension Module.Metadata.Property: Encodable {
    func encode(to encoder: inout Encoder) throws {
        try encoder.encode(value.name, at: 0)
        try encoder.encode(value.documentation, at: 1)
        try encoder.encode(getter, at: 2)
        try encoder.encode(setter, at: 3)
    }
}
