//
//  Created by Anton Spivak
//

/// Defines an importable module that the host selects through `modules`.
///
/// The optional source runs after Swift exports are installed and before session startup.
/// It can use lazy imports from exported type annotations when their names are available.
///
/// Each interpreter generation reads all instance `@PythonProperty` values from one
/// module instance. The bridge prefers `init(in:)` to `init()` so you can read the
/// startup scope. Static properties need no instance. Stub generation skips all getters.
@attached(
    member,
    names: named(_pModuleName),
    named(_pModuleDocumentation),
    named(_pModuleSource),
    named(_pMakeModule)
)
@attached(extension, conformances: ModuleHost)
public macro PythonExportedModule(
    _ name: String,
    documentation: String? = nil,
    source: String? = nil,
) = #externalMacro(
    module: "PythonMacros",
    type: "PythonExportedModuleMacro",
)

/// Links the Swift typealiases in an extension to names defined by the module's Python source.
@attached(member, names: prefixed(__p_))
public macro PythonExportedModule() =
    #externalMacro(module: "PythonMacros", type: "PythonExportedModuleMacro")

/// Represents an enum as the union of its associated values. Cases have no Python wrapper.
/// Each case must have a single, distinguishable payload. Declare just Encodable
/// or Decodable when the enum only crosses the boundary in one direction.
@attached(
    member,
    conformances: Encodable,
    Decodable,
    names: named(_pCases),
    named(init(from:in:)),
    named(encode(to:))
)
@attached(extension, conformances: _PUnion, Encodable, Decodable)
public macro PythonUnion() = #externalMacro(module: "PythonMacros", type: "PythonUnionMacro")

/// Exports a Swift class. The nearest exported Swift ancestor supplies its Python base.
@attached(member, names: prefixed(__p_), named(__p_identity))
@attached(memberAttribute)
@attached(
    extension,
    conformances: _PClass,
    names: named(_pIdentity)
)
public macro PythonExportedClass(
    _ name: String? = nil,
    module: any ModuleHost.Type? = nil,
    documentation: String? = nil,
) = #externalMacro(module: "PythonMacros", type: "PythonExportedClassMacro")

/// Binds a Swift struct to a class in an importable Python module.
///
/// The struct retains the Python instance. Its properties and methods, including
/// class methods, support synchronous access inside `Session.enqueue` or a Swift export.
/// An async instance method can also be called directly from a Swift task.
@attached(memberAttribute)
@attached(
    member,
    conformances: Encodable,
    Decodable,
    names: named(_pImport),
    named(__p_reference)
)
@attached(
    extension,
    conformances: _PImported,
    Encodable,
    Decodable,
    Sendable,
    names: named(init(from:in:)),
    named(encode(to:)),
    named(callAsFunction(_:))
)
public macro PythonImportedClass(
    module: String,
    name: String,
) = #externalMacro(module: "PythonMacros", type: "PythonImportedClassMacro")

/// Exports a Swift implementation or binds a throwing signature to a Python method.
///
/// The bridge supplies an exported function's leading `_ context: Context` argument.
/// Python callers can pass other unlabeled parameters by position or by name.
/// Labeled parameters are keyword-only and use the Swift argument label.
/// A generic export can accept one required `TypeForm<T>` and return `T`.
/// The caller supplies the Python type expression at the call site.
///
/// Static functions on exported classes become Python static methods.
/// Python checks special methods such as `__len__` and `__call__` when used.
/// The bridge reserves `__new__`, `__init__`, `__init_subclass__`, `__del__`,
/// `__getattribute__` and class metadata.
///
/// Declare imported functions without a body. Unlabeled arguments are positional and
/// labels supply Python keywords. Async instance methods run on the object's session
/// or within its current Swift export. Async class methods can take an explicit session.
@attached(peer, names: overloaded, prefixed(__p_))
public macro PythonFunction(
    _ name: String? = nil,
    documentation: String? = nil,
) = #externalMacro(
    module: "PythonMacros",
    type: "PythonFunctionMacro",
)

/// Binds a Swift initializer to a Python class constructor.
///
/// On an imported type, declare a throwing initializer without a body. End its parameters
/// with `in context: Context` for synchronous access or `in session: Session` for an
/// `async throws` initializer on the session's event loop. Other parameters follow the same
/// positional and keyword argument rules as `@PythonFunction`.
///
/// On an exported class, provide the synchronous initializer body. It can receive a `Context`.
/// Labeled arguments are keyword-only in Python.
@attached(peer, names: prefixed(__p_))
public macro PythonInit(documentation: String? = nil) = #externalMacro(
    module: "PythonMacros",
    type: "PythonInitMacro",
)

/// Controls which side of a Python binding can write the property.
public enum PropertyAccess: Sendable {
    /// Imported properties expose a getter. Exports follow the Swift declaration.
    case inferred
    case readOnly
    case readWrite
}

/// Imported properties have a throwing getter. Use `access: .readWrite` to generate
/// a throwing Swift writer such as `$name(_:)`. It accepts a new value or a transform
/// of the current value.
///
/// On an exported module, the initial value becomes a Python global. Reassigning
/// the global in Python does not call a Swift setter.
///
/// On an exported class, `.readOnly` hides the setter from Python. Swift can still initialize
/// Python-backed storage. A projected `.readWrite` property needs a visible Swift setter.
@attached(peer, names: prefixed(__p_), prefixed(`$`))
public macro PythonProperty(
    _ name: String? = nil,
    access: PropertyAccess = .inferred,
    documentation: String? = nil,
) = #externalMacro(module: "PythonMacros", type: "PythonPropertyMacro")

/// Compatibility overload for `isReadOnly:`. Imported properties require a Boolean literal.
@attached(peer, names: prefixed(__p_), prefixed(`$`))
public macro PythonProperty(
    _ name: String? = nil,
    isReadOnly: Bool,
    documentation: String? = nil,
) = #externalMacro(module: "PythonMacros", type: "PythonPropertyMacro")

@_documentation(visibility: internal)
@attached(accessor, names: named(get))
public macro _PythonPropertyGetter() = #externalMacro(
    module: "PythonMacros",
    type: "PythonPropertyGetterMacro",
)

@_documentation(visibility: internal)
@attached(body)
public macro _PythonImportedFunction() = #externalMacro(
    module: "PythonMacros",
    type: "PythonFunctionMacro",
)
