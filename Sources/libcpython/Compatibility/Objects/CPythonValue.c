#include "SwiftPython/CPythonValue.h"

bool
CPython_IsList(PyObject *object)
{
    return PyList_CheckExact(object);
}

CPython_ValueType
CPython_ValueTypeOf(PyObject *object)
{
    if (Py_IsNone(object)) {
        return CPython_ValueNone;
    }

    // bool is an int subclass, so it must be recognized first.
    if (PyBool_Check(object)) {
        return CPython_ValueBool;
    }
    if (PyLong_Check(object)) {
        return CPython_ValueInteger;
    }
    if (PyFloat_CheckExact(object)) {
        return CPython_ValueFloat;
    }

    if (PyUnicode_Check(object)) {
        return CPython_ValueString;
    }
    if (PyBytes_CheckExact(object)) {
        return CPython_ValueBytes;
    }

    if (CPython_IsList(object) || PyTuple_CheckExact(object)) {
        return CPython_ValueSequence;
    }
    if (PyDict_CheckExact(object)) {
        return CPython_ValueDictionary;
    }

    return CPython_ValueUnsupported;
}

bool
CPython_IsCallable(PyObject *object)
{
    return PyCallable_Check(object);
}

bool
CPython_IsModule(PyObject *object)
{
    return PyModule_Check(object);
}

bool
CPython_IsIterator(PyObject *object)
{
    return PyIter_Check(object);
}

bool
CPython_IsAsyncIterator(PyObject *object)
{
    return PyAIter_Check(object);
}

bool
CPython_HasType(PyObject *object, PyObject *type)
{
    // Don't call __class__ or __instancecheck__ while choosing a Swift declaration.
    return PyType_Check(type) && PyObject_TypeCheck(object, (PyTypeObject *)type);
}

int
CPython_FreezeType(PyObject *type)
{
    if (!PyType_Check(type)) {
        PyErr_SetString(PyExc_TypeError, "Expected a native class.");
        return -1;
    }
    return PyType_Freeze((PyTypeObject *)type);
}
