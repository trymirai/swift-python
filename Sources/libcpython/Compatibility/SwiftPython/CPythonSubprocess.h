#ifndef SWIFT_PYTHON_CPYTHON_SUBPROCESS_H
#define SWIFT_PYTHON_CPYTHON_SUBPROCESS_H

#include "CPythonScope.h"

#include <sys/types.h>

CPYTHON_BEGIN_DECLS

typedef struct CPython_Subprocess CPython_Subprocess;

CPython_Subprocesses *_Nullable CPython_NewSubprocesses(void);
void CPython_FreeSubprocesses(CPython_Subprocesses *_Nonnull scope);

/* Any thread may stop the children. Only the interpreter thread may join them. */
void CPython_StopSubprocesses(CPython_Subprocesses *_Nonnull scope);
int CPython_JoinSubprocesses(CPython_Subprocesses *_Nonnull scope);
bool CPython_SubprocessesHaveOpenPipes(CPython_Subprocesses *_Nonnull scope);

/* Prepare borrows the attached scope through registration. Register consumes the
 * record even if spawning fails (pid <= 0). */
CPython_Subprocess *_Nullable CPython_PrepareSubprocess(int input, int output, int error,
                                                        bool new_session, pid_t *_Nonnull group);
void CPython_RegisterSubprocess(CPython_Subprocess *_Nonnull process, pid_t pid);
pid_t CPython_WaitSubprocess(pid_t pid, int *_Nonnull status, int options);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_SUBPROCESS_H */
