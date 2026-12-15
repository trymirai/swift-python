#ifndef SWIFT_PYTHON_CPYTHON_SUBPROCESS_INTERNAL_H
#define SWIFT_PYTHON_CPYTHON_SUBPROCESS_INTERNAL_H

#include "SwiftPython/CPythonSubprocess.h"
#include "CPythonInternal.h"

/* Reserve before spawn. On success the record borrows scope through registration. */
CPYTHON_INTERNAL int CPython_ReserveSubprocess(CPython_Subprocesses *scope, int input, int output,
                                               int error, CPython_Subprocess **result);

/* A NULL scope delegates directly to waitpid. Preserve errno for the POSIX module. */
CPYTHON_INTERNAL pid_t CPython_WaitForChild(CPython_Subprocesses *scope, pid_t pid, int *status,
                                            int options);

#endif /* SWIFT_PYTHON_CPYTHON_SUBPROCESS_INTERNAL_H */
