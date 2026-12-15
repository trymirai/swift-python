//
//  Created by Anton Spivak
//

// MARK: - _ExportSink

@_documentation(visibility: internal)
public protocol _ExportSink {
    mutating func addAlias(
        on module: any ModuleHost.Type,
        name: String,
        path: String,
        type: Any.Type,
    )

    mutating func addFunction(
        on module: any ModuleHost.Type,
        function: _ExportFunction,
    )

    mutating func addValue<Host: ModuleHost, Value: Encodable & SendableMetatype & ~Copyable>(
        _ type: Host.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        getter: @escaping @Sendable (borrowing Host) throws -> Value,
    )

    mutating func addValue<Value: Encodable & SendableMetatype & ~Copyable>(
        _ type: any ModuleHost.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        getter: @escaping @Sendable () throws -> Value,
    )

    mutating func addClass<Instance: _PClass>(
        _ type: Instance.Type,
        module: any ModuleHost.Type,
        name: String,
        documentation: String?,
    )

    mutating func addMethod<Instance: _PClass>(
        _ type: Instance.Type,
        function: _ExportFunction,
    )

    mutating func addInitializer<Instance: _PClass>(
        _ type: Instance.Type,
        function: _ExportFunction,
    )

    mutating func addProperty<Instance: _PClass>(
        _ type: Instance.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        isReadOnly: Bool,
        getter: @escaping @Sendable (Instance, borrowing Context, inout Encoder) throws -> Void,
        setter: (@Sendable (Instance, borrowing Decoder, borrowing Context) throws -> Void)?,
    )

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
    )
}

// An extension's syntax doesn't say whether it extends a module or a class.
// The generated call uses overload resolution to select the class binding here.
public extension _ExportSink {
    @_documentation(visibility: internal)
    mutating func addValue<Instance: _PClass, Value: Encodable & SendableMetatype & ~Copyable>(
        _ type: Instance.Type,
        name: String,
        documentation: String?,
        annotation: _ExportFunction.Annotation?,
        getter: @escaping @Sendable (borrowing Instance) throws -> Value,
    ) {
        addProperty(
            type,
            name: name,
            documentation: documentation,
            annotation: annotation,
            isReadOnly: true,
            getter: { instance, _, encoder in try encoder.encode(getter(instance)) },
            setter: nil,
        )
    }

    @_documentation(visibility: internal)
    mutating func addFunction<Instance: _PClass>(
        on type: Instance.Type,
        function: _ExportFunction,
    ) {
        addMethod(type, function: function)
    }
}
