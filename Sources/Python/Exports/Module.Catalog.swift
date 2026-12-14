//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - Module.Catalog

extension Module {
    struct Catalog {
        private var exports: [Entry] = []

        static func resolve(_ moduleTypes: [any ModuleHost.Type]) throws -> [Module] {
            guard !moduleTypes.isEmpty else {
                return []
            }

            let catalog = Self()
            let classes = try catalog.makeClassDefinitions()
            let classesByModule = Dictionary(grouping: classes.values) { definition in
                ObjectIdentifier(definition.module)
            }

            let selectedModules = Self.modulesIncludingSuperclasses(
                moduleTypes,
                classes: classes,
                classesByModule: classesByModule,
            )

            return try assembleModules(
                selectedModules.values,
                functionsByModule: catalog.functionsByModule(in: selectedModules),
                classesByModule: classesByModule,
            )
        }

        static func duplicateClass() -> Failure {
            failure("A Swift class was exported twice.")
        }

        static func unregisteredClass() -> Failure {
            failure("The Swift class's module is not installed in this session.")
        }

        static func failure(_ message: String) -> Failure {
            Failure(.typeError, message: message)
        }

        private init() {
            var seen = Set<ObjectIdentifier>()
            for provider in Self.discoverProviders() {
                guard seen.insert(ObjectIdentifier(provider)).inserted else {
                    continue
                }
                provider._pExport(to: &self)
            }
        }

        private static func discoverProviders() -> [any _ExportProvider.Type] {
            typealias Provider = any _ExportProvider.Type
            var providers = [Provider]()
            withUnsafeMutablePointer(to: &providers) { collector in
                let context = UnsafeMutableRawPointer(collector)
                unsafe CPython_DiscoverExports(context) { collector, type in
                    let provider = unsafe type.assumingMemoryBound(to: Provider.self).pointee
                    let list = unsafe collector.assumingMemoryBound(to: [Provider].self)
                    unsafe list.pointee.append(provider)
                }
            }

            return providers
        }
    }
}

// MARK: Module.Catalog + Class definitions

private extension Module.Catalog {
    private func makeClassDefinitions() throws -> [ObjectIdentifier: Module.Class] {
        var classes = [ObjectIdentifier: Module.Class]()
        for case let .classDefinition(definition) in exports {
            let key = ObjectIdentifier(definition.type)
            guard classes.updateValue(definition, forKey: key) == nil else {
                throw Self.duplicateClass()
            }
        }

        for (key, definition) in classes {
            if let superclass = Self.exportedSuperclass(of: definition.type, in: classes) {
                classes[key]?.superclass = superclass
            }
        }

        try attachMembers(to: &classes)
        return classes
    }

    private static func exportedSuperclass(
        of type: AnyClass,
        in classes: [ObjectIdentifier: Module.Class],
    ) -> (any _PClass.Type)? {
        var superclass: AnyClass? = _getSuperclass(type)
        while let candidate = superclass {
            if let base = classes[ObjectIdentifier(candidate)] {
                return base.type
            }
            superclass = _getSuperclass(candidate)
        }
        return nil
    }

    private static func modulesIncludingSuperclasses(
        _ requested: [any ModuleHost.Type],
        classes: [ObjectIdentifier: Module.Class],
        classesByModule: [ObjectIdentifier: [Module.Class]],
    ) -> [ObjectIdentifier: any ModuleHost.Type] {
        var selectedModules = [ObjectIdentifier: any ModuleHost.Type]()
        var pending = [ObjectIdentifier]()

        func include(_ module: any ModuleHost.Type) {
            let key = ObjectIdentifier(module)
            if selectedModules.updateValue(module, forKey: key) == nil {
                pending.append(key)
            }
        }

        for type in requested {
            include(type)
        }

        // Adding a module also brings in the bases of its other classes.
        while let module = pending.popLast() {
            for definition in classesByModule[module, default: []] {
                if
                    let superclass = definition.superclass,
                    let parent = classes[ObjectIdentifier(superclass)]
                {
                    include(parent.module)
                }
            }
        }
        return selectedModules
    }

    private func attachMembers(to classes: inout [ObjectIdentifier: Module.Class]) throws {
        for export in exports {
            switch export {
            case let .method(owner, function):
                try Self.validateContext(in: function, at: 1)
                classes[owner]?.methods.append(function)
            case let .initializer(owner, function):
                try Self.attachInitializer(function, owner: owner, to: &classes)
            case let .property(owner, property):
                classes[owner]?.properties.append(property)
            default:
                break
            }
        }
    }

    private static func attachInitializer(
        _ function: Module.Function,
        owner: ObjectIdentifier,
        to classes: inout [ObjectIdentifier: Module.Class],
    ) throws {
        guard function.parameters.count(where: \.isInjected) <= 1 else {
            throw failure("A PythonInit can take at most one Context parameter.")
        }
        if classes[owner]?.initializer != nil {
            throw failure("A class has more than one PythonInit.")
        }
        classes[owner]?.initializer = function
    }
}

// MARK: Module.Catalog + Module assembly

private extension Module.Catalog {
    private static func assembleModules(
        _ selected: some Sequence<any ModuleHost.Type>,
        functionsByModule: [ObjectIdentifier: [Module.Function]],
        classesByModule: [ObjectIdentifier: [Module.Class]],
    ) throws -> [Module] {
        var result = [Module]()
        let sortedModules = selected.sorted { left, right in
            left._pModuleName < right._pModuleName
        }

        for type in sortedModules {
            let name = type._pModuleName
            guard result.last?.name != name else {
                throw Self.failure("Python module '\(name)' was declared twice.")
            }

            let key = ObjectIdentifier(type)
            let module = try makeModule(
                type,
                name: name,
                functions: functionsByModule[key, default: []],
                classes: classesByModule[key, default: []],
            )
            result.append(module)
        }
        return result
    }

    private func functionsByModule(
        in modules: [ObjectIdentifier: any ModuleHost.Type],
    ) -> [ObjectIdentifier: [Module.Function]] {
        var functions = [ObjectIdentifier: [Module.Function]]()
        for case let .function(owner, function) in exports {
            let key = ObjectIdentifier(owner)
            if modules[key] != nil {
                functions[key, default: []].append(function)
            }
        }
        return functions
    }

    private static func validateContext(
        in function: Module.Function,
        at contextIndex: Int,
    ) throws {
        for (index, parameter) in function.parameters.enumerated() {
            if
                case let .context(isUnlabeled) = parameter.kind,
                index != contextIndex || !isUnlabeled
            {
                throw failure("A PythonFunction Context must be the first unlabeled parameter.")
            }
        }
    }

    private static func makeModule(
        _ type: any ModuleHost.Type,
        name: String,
        functions: [Module.Function],
        classes: [Module.Class],
    ) throws -> Module {
        let functions = functions.sorted { left, right in left.name < right.name }
        var names = Set<String>()

        for function in functions {
            try validateContext(in: function, at: 0)
            guard names.insert(function.name).inserted else {
                throw failure("Python export '\(name).\(function.name)' was declared twice.")
            }
        }

        var module = Module(
            name,
            documentation: type._pModuleDocumentation,
            source: type._pModuleSource,
            functions: functions,
        )

        // Classes and functions share the same Python namespace.
        module.classes = classes.sorted { left, right in left.key < right.key }
        for index in module.classes.indices {
            let className = module.classes[index].name
            guard names.insert(className).inserted else {
                throw Self.failure("A class and another export have the same Python name.")
            }
            try module.classes[index].validateMembers()
        }

        return module
    }
}

// MARK: - Module.Catalog.Entry

private extension Module.Catalog {
    enum Entry {
        case classDefinition(Module.Class)

        case method(ObjectIdentifier, Module.Function)
        case initializer(ObjectIdentifier, Module.Function)
        case property(ObjectIdentifier, Module.Class.Property)

        case function(
            module: any ModuleHost.Type,
            function: _ExportFunction,
        )
    }
}

// MARK: - Module.Catalog + _ExportSink

extension Module.Catalog: _ExportSink {
    mutating func addFunction(
        module: any ModuleHost.Type,
        function: _ExportFunction,
    ) {
        exports.append(.function(module: module, function: function))
    }

    mutating func addClass<Instance: _PClass>(
        _ type: Instance.Type,
        module: any ModuleHost.Type,
        name: String,
        documentation: String?,
    ) {
        let definition = Module.Class(
            type: type,
            module: module,
            name: name,
            documentation: documentation,
        )
        exports.append(.classDefinition(definition))
    }

    mutating func addMethod<Instance: _PClass>(
        _ type: Instance.Type,
        function: Module.Function,
    ) {
        exports.append(.method(ObjectIdentifier(type), function))
    }

    mutating func addInitializer<Instance: _PClass>(
        _ type: Instance.Type,
        function: Module.Function,
    ) {
        exports.append(.initializer(ObjectIdentifier(type), function))
    }

    mutating func addProperty<Instance: _PClass>(
        _ type: Instance.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        isReadOnly: Bool,
        getter: @escaping @Sendable (Instance, borrowing Context, inout Encoder) throws -> Void,
        setter: (@Sendable (Instance, borrowing Decoder, borrowing Context) throws -> Void)?,
    ) {
        func makeGetter() -> Module.Function {
            Module.Function(
                "get_" + name,
                parameters: [.receiver],
                returnAnnotation: annotation,
                call: { arguments, context, encoder in
                    try getter(arguments.receiver(as: type), context, &encoder)
                },
            )
        }

        func makeSetter() -> Module.Function? {
            guard !isReadOnly, let setter else {
                return nil
            }

            let parameter = annotation.map { Module.Function.Parameter("value", as: $0) }
                ?? .init("value")

            return Module.Function(
                "set_" + name,
                parameters: [.receiver, parameter],
                call: { arguments, context, encoder in
                    let decoder = unsafe try Decoder(arguments.element(1), in: arguments)
                    let receiver = try arguments.receiver(as: type)

                    try setter(receiver, decoder, context)
                    try encoder.encodeNil()
                },
            )
        }

        let property = Module.Class.Property(
            name: name,
            documentation: documentation,
            getter: makeGetter(),
            setter: makeSetter(),
        )
        exports.append(.property(ObjectIdentifier(type), property))
    }

    mutating func addStoredProperty<
        Instance: _PClass,
        Value: Decodable & SendableMetatype & ~Copyable,
    >(
        _ type: Instance.Type,
        name: String,
        property: Object.Property<Value>,
        documentation: String?,
        annotation: _ExportFunction.Annotation,
        isReadOnly: Bool,
    ) {
        @Sendable
        func write(
            _ instance: Instance,
            _ decoder: borrowing Decoder,
            _: borrowing Context,
        ) throws {
            // Validate with the Swift codec while retaining the original Python object.
            _ = try decoder.decode(Value.self)
            let object = try decoder.object()
            try instance.storePProperty(object, for: property)
        }

        addProperty(
            type,
            name: name,
            documentation: documentation,
            annotation: annotation,
            isReadOnly: isReadOnly,
            getter: { instance, _, encoder in
                try encoder.encode(instance.pPropertyOrNone(property))
            },
            setter: write,
        )
    }
}
