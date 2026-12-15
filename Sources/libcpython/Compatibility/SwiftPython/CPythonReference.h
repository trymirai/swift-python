#ifndef SWIFT_PYTHON_CPYTHON_REFERENCE_H
#define SWIFT_PYTHON_CPYTHON_REFERENCE_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Both return new references. A dead referent resolves to Py_None. */
PyObject *_Nullable CPython_NewWeakReference(PyObject *_Nonnull object);
PyObject *_Nullable CPython_ResolveWeakReference(PyObject *_Nonnull reference);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_REFERENCE_H */
