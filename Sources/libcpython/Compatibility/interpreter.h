#ifndef SWIFT_PYTHON_LIBCPYTHON_INTERPRETER_H
#define SWIFT_PYTHON_LIBCPYTHON_INTERPRETER_H

#include "Python.h"
#include <stdbool.h>
#include <stdint.h>

PyStatus CPython_InitializeRuntime(void);

// Create a detached state for the existing main interpreter or a new subinterpreter.
PyStatus CPython_NewThreadState(PyThreadState *_Nullable *_Nonnull state, bool use_main);
void CPython_AttachThreadState(PyThreadState *_Nonnull state);
void CPython_DetachThreadState(void);
// Release the attached state, ending its interpreter only for subinterpreters.
void CPython_EndThreadState(void);
uintptr_t CPython_InterpreterKey(void);

// Returns zero or an errno value. After a swap the caller owns the old tree at staged.
int CPython_PublishDirectory(const char *_Nonnull staged, const char *_Nonnull destination);

typedef struct CPython_Subprocesses CPython_Subprocesses;
typedef struct CPython_Subprocess CPython_Subprocess;

CPython_Subprocesses *_Nullable CPython_NewSubprocesses(void);
void CPython_FreeSubprocesses(CPython_Subprocesses *_Nonnull scope);

// Interruption may signal children from another thread. Only the interpreter thread joins them.
void CPython_StopSubprocesses(CPython_Subprocesses *_Nonnull scope);
int CPython_JoinSubprocesses(CPython_Subprocesses *_Nonnull scope);
bool CPython_SubprocessesHaveOpenPipes(CPython_Subprocesses *_Nonnull scope);

// Registration consumes the prepared record even if the spawn failed (pid <= 0).
CPython_Subprocess *_Nullable CPython_PrepareSubprocess(int input, int output, int error,
                                                       bool new_session, pid_t *_Nonnull group);
void CPython_RegisterSubprocess(CPython_Subprocess *_Nonnull process, pid_t pid);
pid_t CPython_WaitSubprocess(pid_t pid, int *_Nonnull status, int options);

// Both handles are borrowed for the same synchronous Swift attachment.
typedef struct {
    void *_Nullable context;
    CPython_Subprocesses *_Nullable subprocesses;
} CPython_Scope;

CPython_Scope CPython_SetScope(CPython_Scope scope);
bool CPython_InSession(void);
void *_Nullable CPython_CurrentScope(void);
CPython_Subprocesses *_Nullable CPython_CurrentSubprocesses(void);

// Each operation creates a marker. Reentrant callbacks borrow it to enter the same context.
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

// An asyncio handle may restore an earlier operation's context on this same thread.
bool CPython_HasOperationAccess(void);
int CPython_ContextBelongsToOperation(PyObject *_Nonnull context);

// Takes ownership of context even if creating the function fails.
PyObject *_Nullable CPython_NewFunction(
    void *_Nullable context,
    PyObject *_Nullable (*_Nonnull call)(void *_Nullable context, PyObject *_Nullable arguments),
    void (*_Nonnull destroy)(void *_Nullable context));

PyObject *_Nullable CPython_Call2(PyObject *_Nonnull function, PyObject *_Nonnull first,
                                  PyObject *_Nonnull second);
PyObject *_Nullable CPython_Call3(PyObject *_Nonnull function, PyObject *_Nonnull first,
                                  PyObject *_Nonnull second, PyObject *_Nonnull third);

// The attachment borrows both fields until it restores the previous evaluation.
typedef struct {
    void *_Nullable context;
    bool (*_Nonnull interrupt)(void *_Nullable context);
} CPython_Evaluation;

CPython_Evaluation *_Nullable CPython_SetEvaluation(CPython_Evaluation *_Nullable evaluation);
int CPython_CheckEvaluation(void);
PyObject *_Nullable CPython_CallInterruptibly(PyObject *_Nonnull function,
                                              PyObject *_Nonnull const *_Nullable arguments,
                                              size_t argument_count);

void CPython_RequestEvaluationInterrupt(PyInterpreterState *_Nonnull interpreter);

PyObject *_Nullable CPython_DriveEventLoop(PyObject *_Nonnull self,
                                          PyObject *_Nonnull const *_Nonnull args,
                                          Py_ssize_t nargs);
void CPython_ResumeDeferredInterruption(void);

void CPython_RaiseSwiftError(const char *_Nonnull name, const char *_Nonnull message,
                             Py_ssize_t size);
void CPython_RaiseKeyboardInterrupt(void);
int CPython_IsKeyError(void);

// Both return new references. Traceback formatting requires the execution module to be loaded.
PyObject *_Nullable CPython_ExceptionName(PyObject *_Nonnull exception);
PyObject *_Nullable CPython_ExceptionTraceback(PyObject *_Nonnull exception);

typedef enum {
    CPython_ValueNone,
    CPython_ValueBool,
    CPython_ValueInteger,
    CPython_ValueFloat,
    CPython_ValueString,
    CPython_ValueBytes,

    CPython_ValueSequence,
    CPython_ValueDictionary,
    CPython_ValueUnsupported,
} CPython_ValueType;

CPython_ValueType CPython_ValueTypeOf(PyObject *_Nonnull object);
bool CPython_IsList(PyObject *_Nonnull object);

int CPython_BufferIsSupported(PyObject *_Nonnull object, int writable,
                              PyObject *_Nonnull array_type);

// Takes ownership of value even if creating the capsule fails.
PyObject *_Nullable CPython_NewPeer(void *_Nonnull value, void (*_Nonnull destroy)(void *_Nonnull));
void *_Nullable CPython_GetPeer(PyObject *_Nonnull capsule);
int CPython_FreezeType(PyObject *_Nonnull type);

PyObject *_Nullable CPython_NewWeakReference(PyObject *_Nonnull object);
PyObject *_Nullable CPython_ResolveWeakReference(PyObject *_Nonnull reference);

typedef void (*CPython_ExportConsumer)(void *_Nonnull collector, const void *_Nonnull record);
typedef void (*CPython_ExportRegistration)(void *_Nonnull collector,
                                           CPython_ExportConsumer _Nonnull consume);
void CPython_RegisterExport(CPython_ExportRegistration _Nonnull registration);
void CPython_DiscoverExports(void *_Nonnull collector, CPython_ExportConsumer _Nonnull consume);

int CPython_NewPipe(int *_Nonnull reader, int *_Nonnull writer);
#ifdef __linux__
ssize_t CPython_WriteFileDescriptor(int fd, const void *_Nonnull data, size_t size);
#endif

int CPython_WaitForSocket(int fd, bool writing, int64_t timeout);

#endif /* SWIFT_PYTHON_LIBCPYTHON_INTERPRETER_H */
