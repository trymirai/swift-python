#include "SwiftPython/CPythonError.h"

#include <string.h>

// Return an owned reference. A dotted exception name may only refer to an
// already loaded module in this interpreter. Never import while raising.
static PyObject *
exception_type(const char *name)
{
    const char *dot = strrchr(name, '.');
    PyObject *type = NULL;
    if (dot == NULL) {
        type = Py_XNewRef(PyDict_GetItemString(PyEval_GetBuiltins(), name));
    } else {
        PyObject *key = PyUnicode_FromStringAndSize(name, dot - name);
        PyObject *module = key ? PyImport_GetModule(key) : NULL;
        Py_XDECREF(key);
        if (module && PyModule_Check(module)) {
            type = Py_XNewRef(PyDict_GetItemString(PyModule_GetDict(module), dot + 1));
        }
        Py_XDECREF(module);
    }

    // Keep control-flow exceptions such as SystemExit out of the bridge.
    if (!type || !PyExceptionClass_Check(type) || PyObject_IsSubclass(type, PyExc_Exception) != 1) {
        Py_XDECREF(type);
        PyErr_Clear();
        return Py_NewRef(PyExc_RuntimeError);
    }
    return type;
}

void
CPython_RaiseSwiftError(const char *name, const char *message, Py_ssize_t size)
{
    PyObject *type = exception_type(name);
    PyObject *text = PyUnicode_FromStringAndSize(message, size);
    if (text) {
        PyErr_SetObject(type, text);
        Py_DECREF(text);
    }
    Py_DECREF(type);
}

int
CPython_IsKeyError(void)
{
    return PyErr_ExceptionMatches(PyExc_KeyError);
}

void
CPython_RaiseKeyboardInterrupt(void)
{
    PyErr_SetNone(PyExc_KeyboardInterrupt);
}

PyObject *
CPython_ExceptionName(PyObject *exception)
{
    return PyType_GetName(Py_TYPE(exception));
}

static inline bool
has_traceback(PyObject *exception)
{
    // Direct conversion errors can have a message but no Python frames.
    PyObject *trace = PyException_GetTraceback(exception);
    if (trace == NULL) {
        return false;
    }
    Py_DECREF(trace);
    return true;
}

static PyObject *
loaded_execution_module(void)
{
    // Importing the formatter during setup or teardown could mask the original exception.
    PyObject *name = PyUnicode_FromString("_swift_python_runtime.execution");
    if (name == NULL) {
        return NULL;
    }

    PyObject *module = PyImport_GetModule(name);
    Py_DECREF(name);
    return module;
}

PyObject *
CPython_ExceptionTraceback(PyObject *exception)
{
    if (!has_traceback(exception)) {
        return NULL;
    }

    PyObject *module = loaded_execution_module();
    if (module == NULL) {
        return NULL;
    }

    PyObject *result = PyObject_CallMethod(module, "_format_traceback", "O", exception);
    Py_DECREF(module);
    return result;
}
