#include "../embedded.h"
#include "../interpreter.h"

static _Thread_local CPython_Scope current_scope;

CPython_Scope
CPython_SetScope(CPython_Scope scope)
{
    CPython_Scope previous = current_scope;
    current_scope = scope;
    return previous;
}

bool
CPython_InSession(void)
{
    return current_scope.context != NULL;
}

void *
CPython_CurrentScope(void)
{
    // An asyncio handle can belong to a previous operation on this same thread.
    return CPython_HasOperationAccess() ? current_scope.context : NULL;
}

CPython_Subprocesses *
CPython_CurrentSubprocesses(void)
{
    return current_scope.subprocesses;
}

PyStatus
CPython_InitializeRuntime(void)
{
    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);

    config.install_signal_handlers = 0;
    config.site_import = 0;
    config.write_bytecode = 0;

    PyStatus status = CPython_Initialize(&config);
    PyConfig_Clear(&config);

    // The first session may reuse this thread. Leave it detached from the main interpreter.
    if (PyThreadState_GetUnchecked() != NULL) {
        CPython_DetachThreadState();
    }
    return status;
}

static inline void
delete_main_thread_state(PyThreadState *state)
{
    // The process owns the main interpreter. Only the attachment belongs to us.
    PyThreadState_Clear(state);
    PyThreadState_DeleteCurrent();
}

static void
delete_bootstrap_state(PyThreadState *bootstrap, bool created_interpreter)
{
    // Creation switches to the new GIL. Free the temporary state under the main GIL.
    if (created_interpreter) {
        CPython_DetachThreadState();
    }

    if (PyThreadState_GetUnchecked() == NULL) {
        CPython_AttachThreadState(bootstrap);
    }

    delete_main_thread_state(bootstrap);
}

static PyStatus
new_subinterpreter(PyThreadState *bootstrap, PyThreadState **state)
{
    // Keep fork disabled. CPython's child cleanup requires the main interpreter.
    PyInterpreterConfig config = _PyInterpreterConfig_INIT;
    config.allow_exec = 1;
    config.allow_daemon_threads = 1;

    CPython_AttachThreadState(bootstrap);
    PyStatus status = Py_NewInterpreterFromConfig(state, &config);
    delete_bootstrap_state(bootstrap, *state != NULL);
    return status;
}

PyStatus
CPython_NewThreadState(PyThreadState **state, bool use_main)
{
    *state = NULL;
    if (!Py_IsInitialized()) {
        return PyStatus_Error("Initialize the Python runtime before creating an interpreter.");
    }

    PyThreadState *bootstrap = PyThreadState_New(PyInterpreterState_Main());
    if (bootstrap == NULL) {
        return PyStatus_NoMemory();
    }

    if (!use_main) {
        return new_subinterpreter(bootstrap, state);
    }

    *state = bootstrap;
    return PyStatus_Ok();
}

void
CPython_EndThreadState(void)
{
    PyThreadState *state = PyThreadState_Get();
    if (PyThreadState_GetInterpreter(state) == PyInterpreterState_Main()) {
        delete_main_thread_state(state);
    } else {
        Py_EndInterpreter(state);
    }
}

void
CPython_AttachThreadState(PyThreadState *state)
{
    PyEval_RestoreThread(state);
}

void
CPython_DetachThreadState(void)
{
    PyEval_SaveThread();
}

uintptr_t
CPython_InterpreterKey(void)
{
    PyThreadState *state = PyThreadState_GetUnchecked();
    return state == NULL ? 0 : (uintptr_t)PyThreadState_GetInterpreter(state);
}
