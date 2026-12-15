#include "CPythonSubprocessInternal.h"
#include "CPythonChild.h"

#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <sys/wait.h>

struct CPython_Subprocess {
    CPython_Subprocesses *scope;
    CPython_Subprocess *next;
    pid_t pid;
    CPython_ChildPipes pipes;
};

// Only the interpreter thread changes the list. An interrupting thread can
// signal children under the lock while the interpreter blocks in read or waitid.
struct CPython_Subprocesses {
    pthread_mutex_t lock;

    CPython_Subprocess *children;
    bool stopping;
};

CPython_Subprocesses *
CPython_NewSubprocesses(void)
{
    CPython_Subprocesses *scope = calloc(1, sizeof(*scope));
    if (scope != NULL && pthread_mutex_init(&scope->lock, NULL) != 0) {
        free(scope);
        return NULL;
    }
    return scope;
}

static inline bool
subprocesses_are_stopping(CPython_Subprocesses *scope)
{
    pthread_mutex_lock(&scope->lock);
    bool stopping = scope->stopping;
    pthread_mutex_unlock(&scope->lock);
    return stopping;
}

static inline void
stop_children_locked(CPython_Subprocesses *scope)
{
    for (CPython_Subprocess *child = scope->children; child != NULL; child = child->next) {
        CPython_StopChild(child->pid);
    }
}

void
CPython_StopSubprocesses(CPython_Subprocesses *scope)
{
    pthread_mutex_lock(&scope->lock);
    if (!scope->stopping) {
        scope->stopping = true;
        stop_children_locked(scope);
    }
    pthread_mutex_unlock(&scope->lock);
}

int
CPython_ReserveSubprocess(CPython_Subprocesses *scope, int input, int output, int error,
                          CPython_Subprocess **result)
{
    if (subprocesses_are_stopping(scope)) {
        return ECANCELED;
    }

    // Allocate before spawning so a successful fork always has an owner.
    CPython_Subprocess *child = calloc(1, sizeof(*child));
    if (child == NULL) {
        return ENOMEM;
    }
    child->scope = scope;
    child->pipes = CPython_ObserveChildPipes(input, output, error);
    *result = child;
    return 0;
}

void
CPython_RegisterSubprocess(CPython_Subprocess *child, pid_t pid)
{
    if (pid <= 0) {
        free(child);
        return;
    }

    child->pid = pid;
    CPython_Subprocesses *scope = child->scope;

    pthread_mutex_lock(&scope->lock);
    child->next = scope->children;
    scope->children = child;

    // Stop can race with the spawn between preparation and registration.
    if (scope->stopping) {
        CPython_StopChild(pid);
    }
    pthread_mutex_unlock(&scope->lock);
}

// Return the link so reaping can unlink the child without a second traversal.
static CPython_Subprocess **
find_child_locked(CPython_Subprocesses *scope, pid_t pid)
{
    CPython_Subprocess **entry = &scope->children;
    while (*entry != NULL && (*entry)->pid != pid) {
        entry = &(*entry)->next;
    }
    return entry;
}

static inline bool
can_wait_for_exit(CPython_Subprocesses *scope, pid_t pid, int options)
{
    // The two-step waitid/waitpid path only handles one child's exit.
    if (scope == NULL || pid <= 0 || (options & ~WNOHANG) != 0) {
        return false;
    }

    pthread_mutex_lock(&scope->lock);
    bool managed = *find_child_locked(scope, pid) != NULL;
    pthread_mutex_unlock(&scope->lock);
    return managed;
}

static void
remove_child_locked(CPython_Subprocesses *scope, pid_t pid)
{
    CPython_Subprocess **entry = find_child_locked(scope, pid);
    CPython_Subprocess *child = *entry;
    if (child != NULL) {
        *entry = child->next;
        free(child);
    }
}

static void
forget_child(CPython_Subprocesses *scope, pid_t pid)
{
    pthread_mutex_lock(&scope->lock);
    remove_child_locked(scope, pid);
    pthread_mutex_unlock(&scope->lock);
}

static pid_t
reap_exited_child(CPython_Subprocesses *scope, pid_t pid, int *status)
{
    // Hold the lock until the PID is removed from the interruption thread's list.
    pthread_mutex_lock(&scope->lock);
    pid_t result = CPython_ReapChildGroup(pid, status);
    int error = errno;

    if (result > 0 || (result < 0 && error == ECHILD)) {
        remove_child_locked(scope, pid);
    }
    pthread_mutex_unlock(&scope->lock);

    errno = error;
    return result;
}

static pid_t
wait_for_child(CPython_Subprocesses *scope, pid_t pid, int *status, int options)
{
    // Leave the lock available to the interruption thread while waiting.
    pid_t result = CPython_PeekChildExit(pid, options);
    if (result < 0) {
        int error = errno;
        if (error == ECHILD) {
            forget_child(scope, pid);
        }
        errno = error;
        return -1;
    }

    return result == 0 ? 0 : reap_exited_child(scope, pid, status);
}

pid_t
CPython_WaitForChild(CPython_Subprocesses *scope, pid_t pid, int *status, int options)
{
    if (can_wait_for_exit(scope, pid, options)) {
        return wait_for_child(scope, pid, status, options);
    }

    pid_t result = waitpid(pid, status, options);
    if (scope != NULL && result > 0 && (WIFEXITED(*status) || WIFSIGNALED(*status))) {
        forget_child(scope, result);
    }
    return result;
}

bool
CPython_SubprocessesHaveOpenPipes(CPython_Subprocesses *scope)
{
    for (CPython_Subprocess *child = scope->children; child != NULL; child = child->next) {
        if (CPython_ChildHasOpenPipes(child->pid, &child->pipes)) {
            return true;
        }
    }
    return false;
}

static void
reap_stopped_child(CPython_Subprocesses *scope, pid_t pid)
{
    // The scope is already stopping, so no later stop can signal a reused PID.
    int status;
    pid_t result;
    do {
        result = waitpid(pid, &status, 0);
    } while (result < 0 && errno == EINTR);
    forget_child(scope, pid);
}

static int
join_child(CPython_Subprocesses *scope, pid_t pid)
{
    int status;
    pid_t result;
    do {
        result = wait_for_child(scope, pid, &status, 0);
    } while (result < 0 && errno == EINTR);

    // Other wait APIs can reap a Popen child before the execution ends.
    if (result >= 0 || errno == ECHILD) {
        return 0;
    }

    int error = errno;
    CPython_StopSubprocesses(scope);
    reap_stopped_child(scope, pid);
    return error;
}

int
CPython_JoinSubprocesses(CPython_Subprocesses *scope)
{
    // A failed wait still leaves us responsible for the remaining children.
    int first_error = 0;
    while (scope->children != NULL) {
        int error = join_child(scope, scope->children->pid);
        if (first_error == 0) {
            first_error = error;
        }
    }
    return first_error;
}

void
CPython_FreeSubprocesses(CPython_Subprocesses *scope)
{
    CPython_StopSubprocesses(scope);
    (void)CPython_JoinSubprocesses(scope);

    pthread_mutex_destroy(&scope->lock);
    free(scope);
}
