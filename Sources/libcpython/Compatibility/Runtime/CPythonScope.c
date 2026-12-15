#include "SwiftPython/CPythonOperationContext.h"
#include "SwiftPython/CPythonScope.h"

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
