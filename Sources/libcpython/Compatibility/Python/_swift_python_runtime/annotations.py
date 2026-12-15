"""Resolve qualified references without rewriting string literals or partial names."""

import ast


class AnnotationResolver(ast.NodeTransformer):
    def __init__(self, bindings, resolve_member) -> None:
        self.bindings = {f"{module}.{name}": (module, name) for module, name in bindings}
        self.resolve_member = resolve_member

    def resolve(self, text: str) -> str:
        node = ast.parse(text, mode="eval")
        return ast.unparse(self.visit(node).body)

    def visit_Attribute(self, node):
        binding = self.bindings.get(ast.unparse(node))
        if binding is None:
            return self.generic_visit(node)
        return ast.parse(self.resolve_member(*binding), mode="eval").body
