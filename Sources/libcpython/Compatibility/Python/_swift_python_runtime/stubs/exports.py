"""Render Swift function, class and property metadata as stub declarations."""

from ..exports.functions import (
    Function,
    identifier,
    is_static_method,
    parameter_groups,
    type_parameters,
    validate_property_name,
)
from .annotations import Annotations
from .formatting import documentation, function, indent


def render_function(
    record,
    annotations: Annotations,
    *,
    name=None,
    doc=None,
    decorators=(),
    receiver=False,
    returns=None,
) -> list[str]:
    exported = Function(*record)
    if exported.overloads:
        overload = annotations.import_module("typing", preferred="_typing") + ".overload"
        lines = []
        for variant in exported.overloads:
            lines += render_function(
                variant,
                annotations,
                name=name,
                doc=doc,
                decorators=(*decorators, overload),
                receiver=receiver,
                returns=returns,
            )
        return lines

    name = identifier(name or exported.name) + type_parameters(exported)
    parameters = exported.parameters[1:] if exported.has_receiver else exported.parameters

    def resolve(parameter):
        label, annotation, has_default, _, _ = parameter
        return identifier(label), annotations.resolve(annotation), has_default

    positional, keywords = parameter_groups(parameters, resolve=resolve)
    result = returns or annotations.resolve(exported.returns)
    doc = doc if doc is not None else exported.documentation

    def render(arguments, decorators, doc):
        return function(
            name,
            arguments,
            result,
            asynchronous=exported.asynchronous,
            doc=doc,
            decorators=decorators,
        )

    if not _requires_overloads(positional):
        arguments = ["self"] if receiver else []
        arguments.extend(_parameter(p) for p in positional)
        arguments.extend(_keyword_parameters(keywords))
        return render(arguments, decorators, doc)

    # Each overload accepts a distinct positional count. A required parameter
    # after a default stays required, even when the caller omits that default.
    overload = annotations.import_module("typing", preferred="_typing") + ".overload"
    parameters = positional + keywords
    lines = []
    for count in range(len(positional) + 1):
        arguments = _overload_parameters(parameters, count, receiver)
        if lines:
            lines.append("")
        lines += render(
            arguments,
            decorators if overload in decorators else (*decorators, overload),
            doc if count == 0 else None,
        )
    return lines


def _keyword_parameters(parameters) -> list[str]:
    return ["*", *(_parameter(p) for p in parameters)] if parameters else []


def _overload_parameters(parameters, count: int, receiver: bool) -> list[str]:
    arguments = ["self"] if receiver else []
    arguments += [_parameter(p, default=False) for p in parameters[:count]]
    if count:
        arguments.append("/")
    arguments.extend(_keyword_parameters(parameters[count:]))
    return arguments


def _parameter(parameter, *, default: bool = True) -> str:
    name, annotation, optional = parameter
    return f"{name}: {annotation}" + (" = ..." if optional and default else "")


def _requires_overloads(parameters) -> bool:
    has_default = False
    for _, _, optional in parameters:
        if has_default and not optional:
            return True
        has_default |= optional

    return False


def render_class(record, annotations: Annotations, bindings: dict) -> list[str]:
    _, base, name, doc, constructor, methods, properties = record
    identifier(name)

    bases = ""
    if base is not None:
        owner, member = bindings[base]
        bases = "(" + annotations.resolve((f"{owner}.{member}", [(owner, member)])) + ")"

    members = documentation(doc)
    if members:
        members.append("")
    members += _constructor(constructor, annotations)

    for property_record in sorted(properties, key=lambda record: record[0]):
        members += ["", *_property(property_record, annotations)]
    for method in sorted(methods, key=lambda record: record[0]):
        members += ["", *_method(method, annotations)]

    return [f"class {name}{bases}:", *indent(members)]


def _constructor(record, annotations: Annotations) -> list[str]:
    if record is not None:
        return render_function(record, annotations, name="__init__", receiver=True, returns="None")

    # Without a Swift initializer only the bridge can create instances.
    typing = annotations.import_module("typing", preferred="_typing")
    return function("__new__", ["cls", f"_unavailable: {typing}.Never", "/"], typing + ".Self")


def _method(record, annotations: Annotations) -> list[str]:
    if is_static_method(record):
        decorator = annotations.resolve(("staticmethod", []))
        return render_function(record, annotations, decorators=(decorator,))
    return render_function(record, annotations, receiver=True)


def _property(record, annotations: Annotations) -> list[str]:
    name, doc, getter, setter = record
    validate_property_name(name)

    lines = render_function(
        getter,
        annotations,
        name=name,
        doc=doc,
        decorators=(annotations.resolve(("property", [])),),
        receiver=True,
    )
    if setter is not None:
        lines += [
            "",
            *render_function(
                setter,
                annotations,
                name=name,
                decorators=(name + ".setter",),
                receiver=True,
                returns="None",
            ),
        ]

    return lines
