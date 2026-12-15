#ifndef SWIFT_PYTHON_CPYTHON_FUNCTION_H
#define SWIFT_PYTHON_CPYTHON_FUNCTION_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

typedef PyObject *_Nullable (*CPython_FunctionCall)(void *_Nullable context,
                                                    PyObject *_Nullable arguments);
typedef void (*CPython_FunctionDestroy)(void *_Nullable context);

/* Takes ownership of context even if creating the function fails. */
PyObject *_Nullable CPython_NewFunction(void *_Nullable context, CPython_FunctionCall _Nonnull call,
                                        CPython_FunctionDestroy _Nonnull destroy);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_FUNCTION_H */
