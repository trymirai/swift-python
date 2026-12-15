#ifndef SWIFT_PYTHON_CPYTHON_ERROR_H
#define SWIFT_PYTHON_CPYTHON_ERROR_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

void CPython_RaiseSwiftError(const char *_Nonnull name, const char *_Nonnull message,
                             Py_ssize_t size);
void CPython_RaiseKeyboardInterrupt(void);
int CPython_IsKeyError(void);

/* Successful lookups return new references. A missing traceback or an unloaded
 * execution module can return NULL without setting a Python exception. */
PyObject *_Nullable CPython_ExceptionName(PyObject *_Nonnull exception);
PyObject *_Nullable CPython_ExceptionTraceback(PyObject *_Nonnull exception);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_ERROR_H */
