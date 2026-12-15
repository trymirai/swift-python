#ifndef SWIFT_PYTHON_CPYTHON_THREAD_H
#define SWIFT_PYTHON_CPYTHON_THREAD_H

#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Signals coalesce. The worker binds its event for the lifetime of its thread. */
typedef struct CPython_ThreadEvent CPython_ThreadEvent;

CPython_ThreadEvent *CPython_ThreadEvent_New(void);
void CPython_ThreadEvent_Free(CPython_ThreadEvent *event);

void CPython_ThreadEvent_Bind(CPython_ThreadEvent *event);
bool CPython_ThreadEvent_IsCurrent(const CPython_ThreadEvent *event);

void CPython_ThreadEvent_Signal(CPython_ThreadEvent *event);
void CPython_ThreadEvent_Wait(CPython_ThreadEvent *event);

/* Start a detached worker. Returns zero or a pthread error. */
int CPython_StartThread(void *(*entry)(void *), void *context);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_THREAD_H */
