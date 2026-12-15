#ifndef SWIFT_PYTHON_CPYTHON_SCOPE_H
#define SWIFT_PYTHON_CPYTHON_SCOPE_H

#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

typedef struct CPython_Subprocesses CPython_Subprocesses;

/* Both handles are borrowed until the previous scope is restored on the same thread. */
typedef struct {
    void *_Nullable context;
    CPython_Subprocesses *_Nullable subprocesses;
} CPython_Scope;

CPython_Scope CPython_SetScope(CPython_Scope scope);

/* A stale asyncio context cannot access the current Swift operation. */
void *_Nullable CPython_CurrentScope(void);

/* Native I/O may inspect these handles without the GIL. */
bool CPython_InSession(void);
CPython_Subprocesses *_Nullable CPython_CurrentSubprocesses(void);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_SCOPE_H */
