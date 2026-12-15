#ifndef SWIFT_PYTHON_CPYTHON_CALL_H
#define SWIFT_PYTHON_CPYTHON_CALL_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Arguments are borrowed. Successful calls return a new reference. */
PyObject *_Nullable CPython_Call2(PyObject *_Nonnull function, PyObject *_Nonnull first,
                                  PyObject *_Nonnull second);
PyObject *_Nullable CPython_Call3(PyObject *_Nonnull function, PyObject *_Nonnull first,
                                  PyObject *_Nonnull second, PyObject *_Nonnull third);

PyObject *_Nullable CPython_CallInterruptibly(PyObject *_Nonnull function,
                                              PyObject *_Nonnull const *_Nullable arguments,
                                              size_t argument_count);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_CALL_H */
