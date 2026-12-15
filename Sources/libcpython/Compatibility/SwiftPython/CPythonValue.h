#ifndef SWIFT_PYTHON_CPYTHON_VALUE_H
#define SWIFT_PYTHON_CPYTHON_VALUE_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

typedef enum {
    CPython_ValueNone,
    CPython_ValueBool,
    CPython_ValueInteger,
    CPython_ValueFloat,
    CPython_ValueString,
    CPython_ValueBytes,

    CPython_ValueSequence,
    CPython_ValueDictionary,
    CPython_ValueUnsupported,
} CPython_ValueType;

CPython_ValueType CPython_ValueTypeOf(PyObject *_Nonnull object);
bool CPython_IsList(PyObject *_Nonnull object);
bool CPython_HasType(PyObject *_Nonnull object, PyObject *_Nonnull type);
bool CPython_IsCallable(PyObject *_Nonnull object);
bool CPython_IsModule(PyObject *_Nonnull object);
bool CPython_IsIterator(PyObject *_Nonnull object);
bool CPython_IsAsyncIterator(PyObject *_Nonnull object);
int CPython_FreezeType(PyObject *_Nonnull type);

/* Inspect the exporter beneath any memory views before borrowing its storage. */
int CPython_BufferIsSupported(PyObject *_Nonnull object, int writable,
                              PyObject *_Nonnull array_type);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_VALUE_H */
