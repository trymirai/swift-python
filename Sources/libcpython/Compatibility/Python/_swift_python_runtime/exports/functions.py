"""Generate Python signatures and callables for Swift exports."""

import keyword
import linecache
from collections import namedtuple
from functools import partial
from inspect import Parameter, Signature
from types import ModuleType

from ..async_support import call_export

# Field order follows ExportSchema.Function on the Swift side.
Function = namedtuple(
    "Function",
    "name documentation returns asynchronous parameters native index has_receiver overloads generic shared",
)


class _SwiftDefault:
    def __repr__(self) -> str:
        return "<Swift default>"


_DEFAULT = _SwiftDefault()


def identifier(name: str) -> str:
    if not name.isidentifier() or keyword.iskeyword(name) or name.startswith("__swift_"):
        raise ValueError(f"Invalid Python name {name!r}")

    return name


def module_parts(name: str) -> list[str]:
    return [identifier(part) for part in name.split(".")]


def type_parameters(function: Function) -> str:
    # The exported type parameter is always the entire return type.
    return f"[{identifier(function.returns[0])}]" if function.generic else ""


def is_reserved_member(name: str) -> bool:
    return name.startswith("__") or name in ("_swift_peer", "_swift_fields")


_RESERVED_METHODS = {
    # Native construction, subclassing and destruction.
    "__new__",
    "__init__",
    "__init_subclass__",
    "__del__",
    # Resolving a Swift receiver reads _swift_peer through normal attribute lookup.
    "__getattribute__",
    # Descriptors and metadata used by type creation and introspection.
    "__class__",
    "__dict__",
    "__doc__",
    "__module__",
    "__qualname__",
    "__signature__",
    "__overloads__",
    "__slots__",
    "__weakref__",
}


def is_static_method(record) -> bool:
    function = Function(*record)
    name = function.name

    # Leave protocol checks to Python unless the bridge owns the method.
    special = len(name) > 4 and name.endswith("__")
    if is_reserved_member(name) and (not special or name in _RESERVED_METHODS):
        raise ValueError(f"Reserved native method name {name!r}")
    return not function.has_receiver


def validate_property_name(name: str) -> None:
    if is_reserved_member(identifier(name)):
        raise ValueError("Reserved native property name")


def require_free_name(module: ModuleType, name: str) -> None:
    if name in module.__dict__:
        raise ValueError(f"Python name {module.__name__}.{name} already exists")


def execute_source(source: str, filename: str, namespace: dict) -> None:
    # inspect and tracebacks need the generated source even if compilation fails.
    linecache.cache[filename] = (len(source), None, source.splitlines(keepends=True), filename)
    exec(compile(source, filename, "exec"), namespace)


def import_source(imports: dict[str, str | None]) -> str:
    return "\n".join(
        f"lazy import {name} as {alias}" if alias else f"lazy import {name}"
        for name, alias in sorted(imports.items())
    )


def _annotation(
    value, imports: dict[str, str | None], function_name: str
) -> tuple[str | None, str | None]:
    if value is None or not value[0]:
        return None, None

    text, names = value
    if not names:
        return text, repr(text)
    return text, annotation_expression(text, names, imports, (function_name,))


def annotation_expression(text, names, imports, reserved, *, local_module=None) -> str:
    replacements = {}
    for module, name in names:
        identifier(name)
        root = module_parts(module)[0]
        if module == local_module:
            replacements[module, name] = name
            continue

        # Keep the imports separate from the names exported by the host.
        needs_alias = root in reserved or root in ("__name__", "list", "dict")
        alias = f"__swift_import_{len(imports)}" if needs_alias else None
        alias = imports.setdefault(module, alias)
        if alias:
            replacements[module, name] = f"{alias}.{name}"

    if not replacements:
        return text

    from ..annotations import AnnotationResolver

    return AnnotationResolver(replacements, lambda m, n: replacements[m, n]).resolve(text)


def _bind_parameters(function: Function, imports: dict) -> tuple[str, list, list[Parameter]]:
    declarations = []
    defaults = []
    visible = []

    def bind(record, kind):
        name, annotation, has_default, default, _ = record
        name = identifier(name)
        display, expression = _annotation(annotation, imports, function.name)
        declaration = f"{name}: {expression}" if expression else name

        # Swift checks required arguments before evaluating any default expressions.
        bound_default = _DEFAULT if function.native else default
        if function.native or has_default:
            declaration += f"=__swift_defaults[{len(defaults)}]"
            defaults.append(bound_default)

        declarations.append(declaration)
        visible.append(
            Parameter(
                name,
                kind,
                default=bound_default if has_default else Parameter.empty,
                annotation=display or Parameter.empty,
            )
        )

    positional, keywords = parameter_groups(function.parameters)
    for parameter in positional:
        bind(parameter, Parameter.POSITIONAL_OR_KEYWORD)
    if keywords:
        declarations.append("*")
        for parameter in keywords:
            bind(parameter, Parameter.KEYWORD_ONLY)

    return ", ".join(declarations), defaults, visible


def parameter_groups(parameters, *, resolve=None) -> tuple[list, list]:
    # Resolve stub annotations in declaration order so import aliases remain stable.
    positional = []
    keywords = []
    for record in parameters:
        _, _, _, _, keyword_only = record
        group = keywords if keyword_only else positional
        group.append(record if resolve is None else resolve(record))
    return positional, keywords


def _function_source(
    function: Function, declarations: str, returns: str | None, imports: dict
) -> str:
    # Python puts keyword-only parameters last. Swift still needs declaration order.
    arguments = ", ".join(parameter[0] for parameter in function.parameters)
    if function.parameters:
        arguments += ","

    if function.asynchronous:
        prefix = "async "
        call = f"await __swift_call({function.index}, ({arguments}))"
    else:
        prefix = ""
        call = f"__swift_invoke('call', {function.index}, ({arguments}))"

    return_clause = f" -> {returns}" if returns else ""
    generic = type_parameters(function)
    definition = (
        f"{prefix}def {function.name}{generic}({declarations}){return_clause}:\n"
        f"    {function.documentation!r}\n    return {call}\n"
    )
    return f"{import_source(imports)}\n\n{definition}" if imports else definition


class FunctionFactory:
    def __init__(self, invoke) -> None:
        self._invoke = invoke
        self._call_async = partial(call_export, invoke)

        self.imports: dict[str, set[str]] = {}

    def create(self, record, module: ModuleType):
        function = Function(*record)
        name = identifier(function.name)
        if function.overloads:
            return self._overloaded(function, module)
        imports = {}

        declarations, defaults, visible = _bind_parameters(function, imports)
        if function.generic:
            annotation = expression = identifier(function.returns[0])
        else:
            annotation, expression = _annotation(function.returns, imports, name)
        source = _function_source(function, declarations, expression, imports)
        if imports:
            self.imports.setdefault(module.__name__, set()).update(imports)

        scope = {
            "__name__": module.__name__,
            "__swift_defaults": defaults,
            "__swift_call": self._call_async,
            "__swift_invoke": self._invoke,
        }
        execute_source(source, f"<swift:{module.__name__}.{name}:{function.index}>", scope)
        result = scope.pop(name)
        del scope["__swift_defaults"]

        # Swift allows required parameters after defaults. Keep that order in introspection.
        result.__signature__ = Signature(
            visible,
            return_annotation=annotation or Signature.empty,
            __validate_parameters__=False,
        )
        return result

    def _overloaded(self, function, module):
        records = tuple(Function(*record) for record in function.overloads)
        variants = tuple(self.create(record, module) for record in records)
        name = function.name

        if function.shared:
            dispatch = self.create(_common_signature(function, records), module)
        else:
            signatures = tuple(v.__signature__ for v in variants)

            def bind(args, kwargs):
                for record, signature in zip(records, signatures, strict=True):
                    try:
                        bound = signature.bind(*args, **kwargs)
                    except TypeError:
                        yield None
                    else:
                        yield tuple(bound.arguments.get(p[0], _DEFAULT) for p in record.parameters)

            if function.asynchronous:

                async def dispatch(*args, **kwargs):
                    return await self._call_async(function.index, tuple(bind(args, kwargs)))
            else:

                def dispatch(*args, **kwargs):
                    return self._invoke("call", function.index, tuple(bind(args, kwargs)))

            dispatch.__name__ = dispatch.__qualname__ = name
            dispatch.__module__ = module.__name__
            parameters = (
                [Parameter("self", Parameter.POSITIONAL_OR_KEYWORD)]
                if function.has_receiver
                else []
            )
            dispatch.__signature__ = Signature(
                [
                    *parameters,
                    Parameter("args", Parameter.VAR_POSITIONAL),
                    Parameter("kwargs", Parameter.VAR_KEYWORD),
                ]
            )

        dispatch.__overloads__ = variants
        dispatch.__doc__ = "\n".join(
            f"{name}{variant.__signature__}" + (f"\n{variant.__doc__}" if variant.__doc__ else "")
            for variant in variants
        )
        return dispatch


def _common_signature(function, records):
    def union(annotations):
        if any(not annotation for annotation in annotations):
            return None
        texts = dict.fromkeys(annotation[0] for annotation in annotations)
        imports = [pair for _, imports in annotations for pair in imports]
        return " | ".join(texts), imports

    parameters = []
    for group in zip(*(record.parameters for record in records), strict=True):
        name, _, _, _, keyword = group[0]
        annotation = union([p[1] for p in group])
        parameters.append((name, annotation, any(p[2] for p in group), None, keyword))
    returns = union([record.returns for record in records])
    return function._replace(parameters=parameters, returns=returns, overloads=())
