#include "SwiftPython/CPythonError.h"
#include "SwiftPython/CPythonSubprocess.h"

#include "System/CPythonSubprocessInternal.h"

#include <errno.h>

CPython_Subprocess *
CPython_PrepareSubprocess(int input, int output, int error, bool new_session, pid_t *group)
{
    CPython_Subprocesses *scope = CPython_CurrentSubprocesses();
    if (scope == NULL) {
        PyErr_SetString(PyExc_RuntimeError, "No subprocess scope is attached.");
        return NULL;
    }

    CPython_Subprocess *child = NULL;
    int result = CPython_ReserveSubprocess(scope, input, output, error, &child);
    if (result == ECANCELED) {
        CPython_RaiseKeyboardInterrupt();
        return NULL;
    }
    if (result != 0) {
        PyErr_NoMemory();
        return NULL;
    }

    if (!new_session && *group < 0) {
        *group = 0;
    }
    return child;
}

pid_t
CPython_WaitSubprocess(pid_t pid, int *status, int options)
{
    // The POSIX module releases the GIL before waiting. Only read the thread-local scope.
    return CPython_WaitForChild(CPython_CurrentSubprocesses(), pid, status, options);
}
