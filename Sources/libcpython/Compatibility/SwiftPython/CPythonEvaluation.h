#ifndef SWIFT_PYTHON_CPYTHON_EVALUATION_H
#define SWIFT_PYTHON_CPYTHON_EVALUATION_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Borrow both fields until the previous evaluation is restored on this thread. */
typedef struct {
    void *_Nullable context;
    bool (*_Nonnull interrupt)(void *_Nullable context);
} CPython_Evaluation;

CPython_Evaluation *_Nullable CPython_SetEvaluation(CPython_Evaluation *_Nullable evaluation);
int CPython_CheckEvaluation(void);
void CPython_RequestEvaluationInterrupt(PyInterpreterState *_Nonnull interpreter);

/* The embedded asyncio driver defers interruption across context switches. */
PyObject *_Nullable CPython_DriveEventLoop(PyObject *_Nonnull self,
                                           PyObject *_Nonnull const *_Nonnull args,
                                           Py_ssize_t nargs);
void CPython_ResumeDeferredInterruption(void);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_EVALUATION_H */
