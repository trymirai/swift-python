#ifndef SWIFT_PYTHON_CPYTHON_OPERATION_CONTEXT_H
#define SWIFT_PYTHON_CPYTHON_OPERATION_CONTEXT_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Reentrant callbacks borrow the original marker. Leave in reverse order of entry. */
typedef struct CPython_OperationContext {
    PyObject *_Nullable marker;
    PyObject *_Nullable token;

    struct CPython_OperationContext *_Nullable previous;
    bool active;
} CPython_OperationContext;

int CPython_WatchOperationContexts(void);
int CPython_EnterOperationContext(CPython_OperationContext *_Nonnull context,
                                  PyObject *_Nullable marker);
void CPython_LeaveOperationContext(CPython_OperationContext *_Nonnull context);

/* Asyncio may restore another operation's context on this thread. */
bool CPython_HasOperationAccess(void);
int CPython_ContextBelongsToOperation(PyObject *_Nonnull context);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_OPERATION_CONTEXT_H */
