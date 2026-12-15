#ifndef SWIFT_PYTHON_CPYTHON_CHILD_H
#define SWIFT_PYTHON_CPYTHON_CHILD_H

#include "CPythonInternal.h"
#include <stdbool.h>
#include <sys/types.h>

/* Popen owns the descriptors and can close or reuse them at any time. */
typedef struct {
    int fd;
    dev_t device;
    ino_t inode;
} CPython_ChildPipe;

typedef struct {
    CPython_ChildPipe input;
    CPython_ChildPipe output;
    CPython_ChildPipe error;
} CPython_ChildPipes;

CPYTHON_INTERNAL CPython_ChildPipes CPython_ObserveChildPipes(int input, int output, int error);
CPYTHON_INTERNAL bool CPython_ChildHasOpenPipes(pid_t pid, const CPython_ChildPipes *pipes);

/* Peek reserves the PID. Serialize stop and reap with removal from the owner's list. */
CPYTHON_INTERNAL pid_t CPython_PeekChildExit(pid_t pid, int options);
CPYTHON_INTERNAL void CPython_StopChild(pid_t pid);
CPYTHON_INTERNAL pid_t CPython_ReapChildGroup(pid_t pid, int *status);

#endif /* SWIFT_PYTHON_CPYTHON_CHILD_H */
