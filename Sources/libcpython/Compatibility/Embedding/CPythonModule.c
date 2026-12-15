#include <Python.h>
#include "SwiftPython/CPythonEvaluation.h"
#include "SwiftPython/CPythonOperationContext.h"
#include "SwiftPython/CPythonScope.h"
#include "CPythonCatalog.h"
#include "internal/pycore_unicodeobject.h"

static PyObject *
lookup_module(PyObject *Py_UNUSED(self), PyObject *argument)
{
    const char *name = _PyUnicode_AsUTF8NoNUL(argument);
    if (name == NULL) {
        return NULL;
    }

    const CPythonEmbeddedModule *module = CPython_FindModule(name);
    if (module == NULL) {
        Py_RETURN_NONE;
    }
    return Py_BuildValue("(si)", module->path, module->is_package);
}

static PyObject *
read_resource(PyObject *Py_UNUSED(self), PyObject *argument)
{
    const char *path = _PyUnicode_AsUTF8NoNUL(argument);
    if (path == NULL) {
        return NULL;
    }

    const CPythonEmbeddedResource *entry = CPython_FindResource(path);
    if (entry == NULL) {
        PyErr_SetObject(PyExc_FileNotFoundError, argument);
        return NULL;
    }
    return PyBytes_FromStringAndSize((const char *)entry->bytes, (Py_ssize_t)entry->size);
}

static PyObject *
is_resource_file(PyObject *Py_UNUSED(self), PyObject *argument)
{
    const char *path = _PyUnicode_AsUTF8NoNUL(argument);
    if (path == NULL) {
        return NULL;
    }
    return PyBool_FromLong(CPython_FindResource(path) != NULL);
}

static PyObject *
is_resource_directory(PyObject *Py_UNUSED(self), PyObject *argument)
{
    const char *path = _PyUnicode_AsUTF8NoNUL(argument);
    if (path == NULL) {
        return NULL;
    }
    return PyBool_FromLong(CPython_IsResourceDirectory(path));
}

static int
append_resource_name(void *children, const char *child, size_t size)
{
    PyObject *name = PyUnicode_FromStringAndSize(child, (Py_ssize_t)size);
    if (name == NULL) {
        return -1;
    }
    int status = PyList_Append(children, name);
    Py_DECREF(name);
    return status;
}

static PyObject *
list_resource_children(PyObject *Py_UNUSED(self), PyObject *argument)
{
    const char *path = _PyUnicode_AsUTF8NoNUL(argument);
    if (path == NULL) {
        return NULL;
    }

    PyObject *result = PyList_New(0);
    if (result == NULL) {
        return NULL;
    }
    if (CPython_VisitResourceChildren(path, result, append_resource_name) != 0) {
        Py_DECREF(result);
        return NULL;
    }
    return result;
}

static PyObject *
has_operation_access(PyObject *Py_UNUSED(self), PyObject *Py_UNUSED(args))
{
    // Host streams also require an attached Swift scope.
    return PyBool_FromLong(CPython_CurrentScope() != NULL);
}

static PyObject *
owns_context(PyObject *Py_UNUSED(self), PyObject *context)
{
    int owns = CPython_ContextBelongsToOperation(context);
    return owns < 0 ? NULL : PyBool_FromLong(owns);
}

static PyMethodDef embedded_methods[] = {
    {"drive_event_loop", _PyCFunction_CAST(CPython_DriveEventLoop), METH_FASTCALL, NULL},
    {"has_operation_access", has_operation_access, METH_NOARGS, NULL},
    {"owns_context", owns_context, METH_O, NULL},

    {"read", read_resource, METH_O, "Read one embedded resource."},
    {"module", lookup_module, METH_O, "Find an embedded Python module."},
    {"children", list_resource_children, METH_O, "List immediate resource children."},
    {"is_directory", is_resource_directory, METH_O, NULL},
    {"is_file", is_resource_file, METH_O, NULL},

    {NULL, NULL, 0, NULL},
};

static PyModuleDef_Slot embedded_slots[] = {
    {Py_mod_multiple_interpreters, Py_MOD_PER_INTERPRETER_GIL_SUPPORTED},
    {Py_mod_gil, Py_MOD_GIL_NOT_USED},
    {0, NULL},
};

static struct PyModuleDef embedded_module = {
    PyModuleDef_HEAD_INIT,
    .m_name = "_swift_python",
    .m_doc = "Read-only data embedded by swift-python.",
    .m_size = 0,
    .m_methods = embedded_methods,
    .m_slots = embedded_slots,
};

PyMODINIT_FUNC PyInit__swift_python(void);

PyMODINIT_FUNC
PyInit__swift_python(void)
{
    return PyModuleDef_Init(&embedded_module);
}
