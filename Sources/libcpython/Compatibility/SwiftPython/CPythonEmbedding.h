#ifndef SWIFT_PYTHON_CPYTHON_EMBEDDING_H
#define SWIFT_PYTHON_CPYTHON_EMBEDDING_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Serialize initialization and finalization in the caller. Pass an initialized PyConfig.
 * The caller owns the configuration and any interpreter left initialized on return.
 * Include embedded:/stdlib in explicit search paths to load the embedded library. */
PyStatus CPython_Initialize(PyConfig *config);

/* Install in the current interpreter with an attached thread state.
 * Returns -1 with a Python exception on failure. */
int CPython_InstallEmbeddedImporter(void);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_EMBEDDING_H */
