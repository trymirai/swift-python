#include "SwiftPython/CPythonCall.h"
#include "SwiftPython/CPythonEvaluation.h"

PyObject *
CPython_Call2(PyObject *function, PyObject *first, PyObject *second)
{
    PyObject *arguments[] = {first, second};
    return PyObject_Vectorcall(function, arguments, 2, NULL);
}

PyObject *
CPython_Call3(PyObject *function, PyObject *first, PyObject *second, PyObject *third)
{
    PyObject *arguments[] = {first, second, third};
    return PyObject_Vectorcall(function, arguments, 3, NULL);
}

PyObject *
CPython_CallInterruptibly(PyObject *function, PyObject *const *arguments, size_t argument_count)
{
    if (CPython_CheckEvaluation() != 0) {
        return NULL;
    }
    return PyObject_Vectorcall(function, arguments, argument_count, NULL);
}
