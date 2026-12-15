#ifndef SWIFT_PYTHON_CPYTHON_RUNTIME_H
#define SWIFT_PYTHON_CPYTHON_RUNTIME_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Initialize the process once. The calling thread returns detached. */
PyStatus CPython_InitializeRuntime(void);

/* Create a detached state for the main interpreter or a new subinterpreter. */
PyStatus CPython_NewThreadState(PyThreadState *_Nullable *_Nonnull state, bool use_main);
void CPython_AttachThreadState(PyThreadState *_Nonnull state);
void CPython_DetachThreadState(void);

/* Release the attached state. Only subinterpreters end with their state. */
void CPython_EndThreadState(void);

/* Zero when the current thread has no attached interpreter. */
uintptr_t CPython_InterpreterKey(void);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_RUNTIME_H */
