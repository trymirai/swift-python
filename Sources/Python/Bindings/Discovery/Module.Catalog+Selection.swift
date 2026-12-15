//
//  Created by Anton Spivak
//

extension ModuleDefinition.Catalog {
    static func resolve(_ requested: [any ModuleHost.Type]) throws -> [ModuleDefinition] {
        guard !requested.isEmpty else {
            return []
        }
        return try Self().select(requested)
    }

    private func select(_ requested: [any ModuleHost.Type]) throws -> [ModuleDefinition] {
        let byModule = Dictionary(grouping: definitions) { ObjectIdentifier($0.module) }
        let byType = Dictionary(grouping: definitions) { ObjectIdentifier($0.type) }
        var pending = requested
        var selected = Set<ObjectIdentifier>()
        var modules = [ModuleDefinition]()
        var names = Set<String>()

        // Only declarations reachable through requested modules and their base classes
        // participate in validation. Providers for unrelated modules share the binary.
        while let type = pending.popLast() {
            let key = ObjectIdentifier(type)
            guard selected.insert(key).inserted else {
                continue
            }
            let name = type._pModuleName
            guard names.insert(name).inserted else {
                throw Failure.binding("Python module '\(name)' was declared twice.")
            }
            var classes = byModule[key, default: []]
            for index in classes.indices {
                let instance = classes[index].type
                guard byType[ObjectIdentifier(instance)]?.count == 1 else {
                    throw Failure.duplicateClass()
                }
                var superclass: AnyClass? = _getSuperclass(instance)
                while let candidate = superclass {
                    if let parent = byType[ObjectIdentifier(candidate)]?.first {
                        classes[index].superclass = parent.type
                        pending.append(parent.module)
                        break
                    }
                    superclass = _getSuperclass(candidate)
                }
            }
            modules.append(try makeModule(type, name: name, classes: classes))
        }
        return modules.sorted { $0.name < $1.name }
    }
}

// MARK: ModuleDefinition.Catalog + ModuleDefinition assembly

private extension ModuleDefinition.Catalog {
    private static func validateContext(
        in function: ModuleDefinition.Function,
        at contextIndex: Int,
    ) throws {
        for (index, parameter) in function.parameters.enumerated() where parameter.isInjected {
            guard index == contextIndex, parameter.isUnlabeled else {
                throw Failure
                    .binding("A PythonFunction Context must be the first unlabeled parameter.")
            }
        }
    }

    private func makeModule(
        _ type: any ModuleHost.Type,
        name: String,
        classes: [ModuleDefinition.Class],
    ) throws -> ModuleDefinition {
        let key = ObjectIdentifier(type)
        var names = Set<String>()

        func reserve(_ member: String) throws {
            guard names.insert(member).inserted else {
                throw Failure.binding("Python export '\(name).\(member)' was declared twice.")
            }
        }

        let functions = functions[key, default: []].sorted { $0.name < $1.name }
        for function in functions {
            try Self.validateContext(in: function, at: 0)
        }
        for name in Set(functions.map(\.name)) {
            try reserve(name)
        }

        var module = ModuleDefinition(
            name,
            documentation: type._pModuleDocumentation,
            source: type._pModuleSource,
            functions: functions,
        )

        module.aliases = aliases[key, default: []]
        for alias in module.aliases {
            try reserve(alias.name)
        }

        if let globals = globals[key] {
            let fields = globals.sorted { $0.name < $1.name }
            for field in fields {
                try reserve(field.name)
            }
            module.globals = .init(host: type, fields: fields)
        }

        module.classes = classes.sorted { $0.key < $1.key }
        for index in module.classes.indices {
            let className = module.classes[index].name
            guard names.insert(className).inserted else {
                throw Failure.binding("A class and another export have the same Python name.")
            }
            try attachMembers(to: &module.classes[index])
            try module.classes[index].validateMembers()
        }

        return module
    }

    private func attachMembers(to definition: inout ModuleDefinition.Class) throws {
        for member in members[ObjectIdentifier(definition.type), default: []] {
            switch member {
            case let .method(function):
                try Self.validateContext(in: function, at: function.hasReceiver ? 1 : 0)
                definition.methods.append(function)
            case let .initializer(function):
                guard function.parameters.count(where: \.isInjected) <= 1 else {
                    throw Failure.binding("A PythonInit can take at most one Context parameter.")
                }
                definition.initializers.append(function)
            case let .property(property):
                definition.properties.append(property)
            }
        }
    }
}
