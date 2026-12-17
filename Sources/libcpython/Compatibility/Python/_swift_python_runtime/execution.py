"""Evaluate interactive blocks in an embedded interpreter."""

import ast
import linecache
import os
import site
import sys
import traceback
import weakref
from contextlib import suppress
from types import CodeType

from .async_support import configure_loop, run
from .history import History
from .imports import import_module, import_project, update_imports
from .streams import capture
from .streams import install as install_streams

type _ExceptionDetail = tuple[str, str, str]
type _Reply = tuple[str, str, _ExceptionDetail | None]


def _utf8_text(text: str) -> str:
    # Python exception text may contain lone surrogates that Swift strings cannot represent.
    return text.encode("utf-8", "backslashreplace").decode("utf-8")


def _format_traceback(exception: BaseException) -> str:
    # Exceptions escaping a direct Swift call have no evaluation frame to skip.
    return _utf8_text("".join(traceback.format_exception(exception)))


def _write_exception(stderr, text: str) -> None:
    try:
        stderr.write(text)
    except OSError, ValueError:
        # A failed flush during cleanup could mask the original exception.
        with suppress(OSError, ValueError):
            stderr.close()


def _exception_detail(exception: BaseException) -> _ExceptionDetail:
    # Skip only the frame that caught the exception. Preserve frames from user code.
    exception_type = type(exception)
    name = exception_type.__name__
    report = traceback.TracebackException(
        exception_type,
        exception,
        exception.__traceback__.tb_next,
    )
    text = _utf8_text("".join(report.format()))
    return name, _utf8_text(str(report)), text


def _report_exception(exception: BaseException, stderr, control) -> _ExceptionDetail:
    name, message, text = _exception_detail(exception)
    if not control("interrupted"):
        _write_exception(stderr, text)
    return name, message, text


def _successful_script_exit(exception: BaseException) -> bool:
    if not isinstance(exception, SystemExit):
        return False

    code = exception.code
    return code is None or (isinstance(code, int) and int.__index__(code) == 0)


def _configure_site(package_paths: list[str]) -> None:
    for path in package_paths:
        if os.path.isabs(path):
            site.addsitedir(path)

    site.setquit()
    site.setcopyright()
    site.sethelper()


def _code_objects(code: CodeType):
    pending = [code]
    while pending:
        child = pending.pop()
        pending.extend(value for value in child.co_consts if isinstance(value, CodeType))
        yield child


class _SourceCache:
    def __init__(self) -> None:
        self._sources = {}
        self._block = 0

    def block_filename(self, requested: str | None) -> str:
        self._block += 1
        filename = requested if requested is not None else f"<python-{self._block}>"
        while filename in self._sources:
            filename = f"{filename}#{self._block}"
        return filename

    def remember(self, code: CodeType, source: str, filename: str) -> None:
        entry = (len(source), None, source.splitlines(keepends=True), filename)
        live = 0

        def released(_) -> None:
            nonlocal live
            live -= 1
            if live == 0:
                self._forget(filename, entry)

        # A function defined by the block can outlive the outer code object.
        references = [weakref.ref(child, released) for child in _code_objects(code)]
        live = len(references)

        self._sources[filename] = references
        linecache.cache[filename] = entry

    def _forget(self, filename: str, entry: tuple) -> None:
        self._sources.pop(filename, None)

        # Another loader may have reused the filename while the block was alive.
        if linecache.cache.get(filename) is entry:
            linecache.cache.pop(filename, None)


def configure(
    paths: list[str],
    package_paths: list[str],
    output_limit: int | None,
    read_inputs,
    io: dict[str, int] | None,
    interruption_descriptor,
) -> None:
    global evaluate, initialize, run_script, current_namespace

    update_imports(paths, [])
    install_streams(io, interruption_descriptor)
    configure_loop()
    _configure_site(package_paths)

    execution = _Execution(output_limit, read_inputs)
    current_namespace = execution.current_namespace
    initialize = execution.initialize
    evaluate = execution.evaluate
    run_script = execution.run_script


class _Execution:
    def __init__(self, output_limit: int | None, read_inputs) -> None:
        namespace = sys.modules["__main__"].__dict__
        self.sources = _SourceCache()
        self.history = History(output_limit, read_inputs) if output_limit is not None else None

        self._bind_namespace(namespace)

    def _bind_namespace(self, namespace: dict) -> None:
        # Later assignments must reach the globals used by functions in the startup module.
        self.namespace = namespace
        if self.history is not None:
            self.history.bind(namespace)

    def current_namespace(self) -> dict:
        return self.namespace

    def initialize(self, request: dict, unused, control, io: dict[str, int] | None) -> _Reply:
        def run_source(source: str, filename: str, module_namespace: dict) -> None:
            self._bind_namespace(module_namespace)

            code = compile(
                source,
                filename,
                "exec",
                flags=ast.PyCF_ALLOW_TOP_LEVEL_AWAIT,
                dont_inherit=True,
            )
            self.run_code(code, source, filename, control)

        with capture(control, io) as (stdout, stderr):
            failure = None
            try:
                if "source" in request:
                    run_source(request["source"], "<startup>", self.namespace)
                else:
                    name = request["module"]
                    # Import here so a failed lookup leaves no extra frame in the traceback.
                    if "project" in request:
                        module = import_project(
                            request["project"], name, request["import_paths"], run_source
                        )
                    else:
                        module = import_module(name, run_source)

                    self._bind_namespace(module.__dict__)
            except BaseException as exception:
                failure = _report_exception(exception, stderr, control)

            return stdout.result(), stderr.result(), failure

    def evaluate(
        self,
        request: dict,
        filename: str | None,
        control,
        io: dict[str, int] | None,
    ) -> _Reply:
        return self.execute(
            request["source"],
            filename,
            control,
            io,
            number=request["number"],
        )

    def run_script(
        self,
        request: dict,
        filename: str | None,
        control,
        io: dict[str, int] | None,
    ) -> _Reply:
        return self.execute(
            request["source"],
            filename,
            control,
            io,
            arguments=request["arguments"],
        )

    def _prepare_script(self, filename: str, arguments: list[str]) -> None:
        self.namespace["__name__"] = "__main__"
        self.namespace["__file__"] = filename
        sys.argv = [filename, *arguments]

    def _records_result(self, tree: ast.Module, number: int | None) -> bool:
        if self.history is None or number is None:
            return False
        return bool(tree.body) and isinstance(tree.body[-1], ast.Expr)

    def execute(
        self,
        source: str,
        filename: str | None,
        control,
        io: dict[str, int] | None,
        arguments: list[str] | None = None,
        number: int | None = None,
    ) -> _Reply:
        filename = self.sources.block_filename(filename)
        interactive = arguments is None
        mode = "single" if interactive else "exec"

        recording = False
        result = None

        def display_hook(value):
            nonlocal result
            # Only remember a value after the user's hook displayed it.
            previous_displayhook(value)
            result = value

        def owns_display_hook() -> bool:
            # A block can replace or delete its hook. Leave that choice in place.
            return recording and getattr(sys, "displayhook", None) is display_hook

        with capture(control, io) as (stdout, stderr):
            previous_argv = sys.argv
            failure = None

            try:
                if interactive:
                    tree = ast.parse(source, filename, "exec")
                    if self._records_result(tree, number):
                        previous_displayhook = sys.displayhook
                        sys.displayhook = display_hook
                        recording = True
                    compiled_source = ast.Interactive(body=tree.body)
                else:
                    self._prepare_script(filename, arguments)
                    compiled_source = source

                # Keep compile in the catching frame so syntax errors omit the bridge.
                code = compile(
                    compiled_source,
                    filename,
                    mode,
                    flags=ast.PyCF_ALLOW_TOP_LEVEL_AWAIT,
                    dont_inherit=True,
                )
                self.run_code(code, source, filename, control)

                if owns_display_hook():
                    self.history.remember(number, result)
            except BaseException as exception:
                if interactive or not _successful_script_exit(exception):
                    failure = _report_exception(exception, stderr, control)
            finally:
                if owns_display_hook():
                    sys.displayhook = previous_displayhook

                # Interactive code can also rebind argv.
                sys.argv = previous_argv

            return stdout.result(), stderr.result(), failure

    def run_code(self, code: CodeType, source: str, filename: str, control) -> None:
        namespace = self.namespace
        self.sources.remember(code, source, filename)
        result = eval(code, namespace)
        if result is not None:
            run(result, control)
