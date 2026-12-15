//
//  Created by Anton Spivak
//

internal import libcpython

// MARK: - ModuleDefinition.Catalog

extension ModuleDefinition {
    struct Catalog {
        // Providers can declare members before the class they extend.
        private(set) var definitions: [ModuleDefinition.Class] = []
        private(set) var members: [ObjectIdentifier: [Member]] = [:]

        private(set) var functions: [ObjectIdentifier: [ModuleDefinition.Function]] = [:]
        private(set) var globals: [ObjectIdentifier: [ModuleDefinition.Global]] = [:]
        private(set) var aliases: [ObjectIdentifier: [ModuleDefinition.Alias]] = [:]

        init() {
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

// MARK: - ModuleDefinition.Catalog.Member

extension ModuleDefinition.Catalog {
    enum Member {
        case method(ModuleDefinition.Function)
        case initializer(ModuleDefinition.Function)
        case property(ModuleDefinition.Class.Property)
    }
}

// MARK: - ModuleDefinition.Catalog + _ExportSink

extension ModuleDefinition.Catalog: _ExportSink {
    mutating func addAlias(
        on module: any ModuleHost.Type,
        name: String,
        path: String,
        type: Any.Type,
    ) {
        aliases[ObjectIdentifier(module), default: []].append(
            .init(name: name, path: path, type: ObjectIdentifier(type)),
        )
    }

    mutating func addFunction(
        on module: any ModuleHost.Type,
        function: _ExportFunction,
    ) {
        functions[ObjectIdentifier(module), default: []].append(function)
    }

    mutating func addValue<Host: ModuleHost, Value: Encodable & SendableMetatype & ~Copyable>(
        _ type: Host.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        getter: @escaping @Sendable (borrowing Host) throws -> Value,
    ) {
        addGlobal(
            to: type,
            name: name,
            documentation: documentation,
            annotation: annotation,
            needsInstance: true,
        ) { instance in
            guard let host = instance as? Host else {
                throw Failure.binding("Missing module instance for '\(name)'.")
            }
            return try getter(host)
        }
    }

    mutating func addValue<Value: Encodable & SendableMetatype & ~Copyable>(
        _ type: any ModuleHost.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        getter: @escaping @Sendable () throws -> Value,
    ) {
        addGlobal(
            to: type,
            name: name,
            documentation: documentation,
            annotation: annotation,
            needsInstance: false,
        ) { _ in try getter() }
    }

    private mutating func addGlobal<Value: Encodable & SendableMetatype & ~Copyable>(
        to type: any ModuleHost.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        needsInstance: Bool,
        getter: @escaping @Sendable (borrowing(any ModuleHost)?) throws -> Value,
    ) {
        let field = ModuleDefinition.Global(
            name: name,
            documentation: documentation,
            annotation: annotation ?? .init(Value.self),
            needsInstance: needsInstance,
        ) { instance, index, encoder in
            try encoder.encode(getter(instance), at: index)
        }
        globals[ObjectIdentifier(type), default: []].append(field)
    }
}

// MARK: ModuleDefinition.Catalog + Class registration

extension ModuleDefinition.Catalog {
    mutating func addClass<Instance: _PClass>(
        _ type: Instance.Type,
        module: any ModuleHost.Type,
        name: String,
        documentation: String?,
    ) {
        let definition = ModuleDefinition.Class(
            type: type,
            module: module,
            name: name,
            documentation: documentation,
        )
        definitions.append(definition)
    }

    mutating func addMethod<Instance: _PClass>(
        _ type: Instance.Type,
        function: ModuleDefinition.Function,
    ) {
        members[ObjectIdentifier(type), default: []].append(.method(function))
    }

    mutating func addInitializer<Instance: _PClass>(
        _ type: Instance.Type,
        function: ModuleDefinition.Function,
    ) {
        members[ObjectIdentifier(type), default: []].append(.initializer(function))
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
        func makeGetter() -> ModuleDefinition.Function {
            ModuleDefinition.Function(
                "get_" + name,
                parameters: [.receiver],
                returnAnnotation: annotation,
                call: { arguments, context, encoder in
                    try getter(arguments.receiver(as: type), context, &encoder)
                },
            )
        }

        func makeSetter() -> ModuleDefinition.Function? {
            guard !isReadOnly, let setter else {
                return nil
            }

            let parameter = annotation.map { ModuleDefinition.Function.Parameter("value", as: $0) }
                ?? .init("value")

            return ModuleDefinition.Function(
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

        let property = ModuleDefinition.Class.Property(
            name: name,
            documentation: documentation,
            getter: makeGetter(),
            setter: makeSetter(),
        )
        members[ObjectIdentifier(type), default: []].append(.property(property))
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
