#include "SwiftPython/CPythonFunction.h"
#include "SwiftPython/CPythonRuntime.h"

#include <stdlib.h>

typedef struct {
    uintptr_t interpreter;

    void *context;
    CPython_FunctionCall call;
    CPython_FunctionDestroy destroy;
} SwiftFunction;

static const char capsule_name[] = "swift-python.function";

static void
free_function(SwiftFunction *function)
{
    function->destroy(function->context);
    free(function);
}

static void
destroy_capsule(PyObject *capsule)
{
    SwiftFunction *function = PyCapsule_GetPointer(capsule, capsule_name);
    if (function != NULL) {
        free_function(function);
    }
}

static PyObject *
call_function(PyObject *capsule, PyObject *arguments)
{
    SwiftFunction *function = PyCapsule_GetPointer(capsule, capsule_name);
    if (function == NULL) {
        return NULL;
    }

    if (function->interpreter != CPython_InterpreterKey()) {
        PyErr_SetString(PyExc_RuntimeError, "A Swift callback belongs to another interpreter.");
        return NULL;
    }

    return function->call(function->context, arguments);
}

static PyMethodDef function_method = {
    .ml_name = "_swift_call",
    .ml_meth = call_function,
    .ml_flags = METH_VARARGS,
};

static PyObject *
new_function_capsule(void *context, CPython_FunctionCall call, CPython_FunctionDestroy destroy)
{
    SwiftFunction *function = malloc(sizeof(*function));
    if (function == NULL) {
        destroy(context);
        return PyErr_NoMemory();
    }

    *function = (SwiftFunction){
        .interpreter = CPython_InterpreterKey(),

        .context = context,
        .call = call,
        .destroy = destroy,
    };

    PyObject *capsule = PyCapsule_New(function, capsule_name, destroy_capsule);
    if (capsule == NULL) {
        free_function(function);
    }
    return capsule;
}

PyObject *
CPython_NewFunction(void *context, CPython_FunctionCall call, CPython_FunctionDestroy destroy)
{
    PyObject *capsule = new_function_capsule(context, call, destroy);
    if (capsule == NULL) {
        return NULL;
    }

    PyObject *callable = PyCFunction_NewEx(&function_method, capsule, NULL);
    // On success the callable keeps its own reference to the capsule.
    Py_DECREF(capsule);
    return callable;
}
