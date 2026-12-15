//
//  Created by Anton Spivak
//

// MARK: - _ExportFunction.Annotation

public extension _ExportFunction {
    @_documentation(visibility: internal)
    struct Annotation: Sendable {
        enum Expression: Sendable {
            case text(String, [(module: String, name: String)])
            case exported(String)
            case typeParameter
            case union([Annotation])
            indirect case wrapped(Annotation, prefix: String, suffix: String)
        }

        let expression: Expression
        let isContext: Bool
        let matcher: ArgumentMatcher
        private(set) var typeID: ObjectIdentifier?
        private(set) var aliasPath: String?

        static let typeParameterName = "T"

        public static var typeParameter: Self {
            .init(.typeParameter)
        }

        // The metatype lets Swift check the generic parameter's actual type at expansion.
        public static func typeForm(_: TypeForm<Reference>.Type) -> Self {
            .init(text: "typing.TypeForm[\(typeParameterName)]", imports: [("typing", "TypeForm")])
        }

        // Swift erases aliases, so the macro supplies the spelling at the use site.
        public func referring(to path: String) -> Self {
            var result = self
            result.aliasPath = path
            return result
        }

        init(
            text: String,
            imports: [(module: String, name: String)] = [],
            isContext: Bool = false,
            matcher: ArgumentMatcher = .opaque,
        ) {
            self.expression = .text(text, imports)
            self.isContext = isContext
            self.matcher = matcher
        }

        private init(_ expression: Expression, matcher: ArgumentMatcher = .opaque) {
            self.expression = expression
            self.isContext = false
            self.matcher = matcher
        }

        /// A name in a registered module or the standard library.
        static func named(_ name: String, in module: String) -> Self {
            .init(text: "\(module).\(name)", imports: [(module, name)])
        }

        static func literal(_ values: [String]) -> Self {
            guard !values.isEmpty else {
                return .named("Never", in: "typing")
            }
            let literal = ResolvedAnnotation.literal(values)
            return .init(text: literal.text, imports: literal.imports, matcher: .choices(values))
        }

        public init<Element: BitwiseCopyable>(_: Span<Element>.Type) {
            self = .buffer(writable: false)
        }

        public init<Element: BitwiseCopyable>(_: MutableSpan<Element>.Type) {
            self = .buffer(writable: true)
        }

        private static func buffer(writable: Bool) -> Self {
            let types = (writable ? [] : ["bytes"]) + ["bytearray", "memoryview"]
            let elements = types.map { Self.named($0, in: "builtins") } + [.named(
                "array",
                in: "array",
            )]
            return .init(
                .union(elements),
                matcher: .buffer(writable: writable),
            )
        }

        public init<T: ~Copyable & ~Escapable>(_ type: T.Type) {
            self.init(reflecting: type)
        }

        public init<T>(_ type: T.Type) {
            self = Self.known(for: type) ?? Self(reflecting: type)
            typeID = ObjectIdentifier(type)
        }

        private init<T: ~Copyable & ~Escapable>(reflecting type: T.Type) {
            let (text, matcher) = Self.reflectedType(type)
            self.init(
                text: text,
                isContext: ObjectIdentifier(type) == ObjectIdentifier(Context.self),
                matcher: matcher,
            )
        }

        private static func known(for type: Any.Type) -> Self? {
            if type is any Bytes.Type {
                return .init(
                    text: "builtins.bytes",
                    imports: [("builtins", "bytes")],
                    matcher: .bytes,
                )
            }
            switch type {
            case is Callable.Type:
                return .init(
                    text: "typing.Callable[..., object]",
                    imports: [("typing", "Callable")],
                    matcher: .callable,
                )
            case is Module.Type:
                return .init(
                    text: "types.ModuleType",
                    imports: [("types", "ModuleType")],
                    matcher: .module,
                )
            case is Iterator.Type:
                return .init(
                    text: "typing.Iterator[typing.Any]",
                    imports: [("typing", "Iterator"), ("typing", "Any")],
                    matcher: .iterator,
                )
            case is AsyncIterator.Type:
                return .init(
                    text: "typing.AsyncIterator[typing.Any]",
                    imports: [("typing", "AsyncIterator"), ("typing", "Any")],
                    matcher: .asyncIterator,
                )
            default:
                break
            }
            if let union = type as? any _PUnion.Type {
                let variants = union._pCases
                return .init(
                    .union(variants),
                    matcher: .union(variants.map(\.matcher)),
                )
            }
            if let choices = type as? any(RawRepresentable<String> & CaseIterable).Type {
                return stringCases(choices)
            }
            if let imported = type as? any _PImported.Type {
                let binding = imported._pImport
                return .init(
                    text: "\(binding.module).\(binding.name)",
                    imports: [binding],
                    matcher: .imported(binding.module, binding.name),
                )
            }
            if let container = type as? any AnnotationContainer.Type {
                return container.annotation
            }
            if type is any _PClass.Type {
                let key = String(reflecting: type)
                return .init(.exported(key), matcher: .exported(key))
            }
            if let raw = type as? any RawRepresentable.Type {
                return rawAnnotation(for: raw)
            }
            return nil
        }

        private static func stringCases<T: RawRepresentable & CaseIterable>(_ type: T.Type) -> Self
            where T.RawValue == String
        {
            .literal(type.allCases.map(\.rawValue))
        }

        private static func rawAnnotation<T: RawRepresentable>(for _: T.Type) -> Self {
            Self(T.RawValue.self)
        }

        fileprivate func wrapped(
            prefix: String,
            suffix: String,
            matching matcher: ArgumentMatcher,
        ) -> Self {
            .init(
                .wrapped(self, prefix: prefix, suffix: suffix),
                matcher: matcher,
            )
        }

        private static func reflectedType<T: ~Copyable & ~Escapable>(
            _ type: T.Type,
        ) -> (String, ArgumentMatcher) {
            if let builtin = BuiltinType(representing: type) {
                return (builtin.rawValue, .scalar(builtin))
            }

            // Only the erased parameter initializer needs a fallback for container shapes.
            return switch String(reflecting: type) {
            case let name where name.hasPrefix("Swift.Array<"):
                ("list", .scalar(.list))
            case let name where name.hasPrefix("Swift.Dictionary<"):
                ("dict", .scalar(.dictionary))
            case let name where name.hasPrefix("Swift.Optional<"):
                ("object | None", .opaque)
            default:
                ("object", .opaque)
            }
        }
    }
}

// MARK: - AnnotationContainer

private protocol AnnotationContainer {
    static var annotation: _ExportFunction.Annotation { get }
}

// MARK: - Optional + AnnotationContainer

extension Optional: AnnotationContainer where Wrapped: Copyable {
    fileprivate static var annotation: _ExportFunction.Annotation {
        let value = _ExportFunction.Annotation(Wrapped.self)
        return value.wrapped(prefix: "", suffix: " | None", matching: .optional(value.matcher))
    }
}

// MARK: - Array + AnnotationContainer

extension Array: AnnotationContainer {
    fileprivate static var annotation: _ExportFunction.Annotation {
        _ExportFunction.Annotation(Element.self).wrapped(
            prefix: "list[",
            suffix: "]",
            matching: .scalar(.list),
        )
    }
}

// MARK: - Dictionary + AnnotationContainer

extension Dictionary: AnnotationContainer where Key == String {
    fileprivate static var annotation: _ExportFunction.Annotation {
        _ExportFunction.Annotation(Value.self).wrapped(
            prefix: "dict[str, ",
            suffix: "]",
            matching: .scalar(.dictionary),
        )
    }
}
