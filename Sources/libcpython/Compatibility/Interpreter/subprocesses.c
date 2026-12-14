#include "../interpreter.h"

#include <errno.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

typedef struct {
    int fd;

    dev_t device;
    ino_t inode;
} Pipe;

struct CPython_Subprocess {
    pid_t pid;
    CPython_Subprocess *next;

    // Python owns the parent ends of Popen's pipes and may close them at any time.
    Pipe input;
    Pipe output;
    Pipe error;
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

static inline Pipe
observe_pipe(int fd)
{
    struct stat info;
    if (fd < 0 || fstat(fd, &info) != 0 || !S_ISFIFO(info.st_mode)) {
        return (Pipe){.fd = -1};
    }
    return (Pipe){fd, info.st_dev, info.st_ino};
}

static inline bool
pipe_is_open(const Pipe *pipe)
{
    // A later open may have reused the descriptor number.
    struct stat info;
    return pipe->fd >= 0 && fstat(pipe->fd, &info) == 0 &&
           info.st_dev == pipe->device && info.st_ino == pipe->inode;
}

static inline bool
child_has_open_pipe(const CPython_Subprocess *child)
{
    return pipe_is_open(&child->input) || pipe_is_open(&child->output) ||
           pipe_is_open(&child->error);
}

static inline bool
subprocesses_are_stopping(CPython_Subprocesses *scope)
{
    pthread_mutex_lock(&scope->lock);
    bool stopping = scope->stopping;
    pthread_mutex_unlock(&scope->lock);
    return stopping;
}

static int
peek_child(pid_t pid, int options, siginfo_t *info)
{
    // Keep the leader's PID reserved until the final group signal and reap.
    *info = (siginfo_t){0};
    return waitid(P_PID, (id_t)pid, info, WEXITED | WNOWAIT | options);
}

static inline void
stop_child(pid_t pid)
{
    // A native wait outside Popen may already have reaped this child.
    siginfo_t info;
    if (peek_child(pid, WNOHANG, &info) < 0 && errno == ECHILD) {
        return;
    }

    // Cancellation can arrive before the child establishes its process group.
    (void)kill(pid, SIGKILL);
    (void)kill(-pid, SIGKILL);
}

static inline void
stop_children_locked(CPython_Subprocesses *scope)
{
    for (CPython_Subprocess *child = scope->children; child != NULL; child = child->next) {
        stop_child(child->pid);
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

CPython_Subprocess *
CPython_PrepareSubprocess(int input, int output, int error, bool new_session, pid_t *group)
{
    if (subprocesses_are_stopping(CPython_CurrentSubprocesses())) {
        CPython_RaiseKeyboardInterrupt();
        return NULL;
    }

    if (!new_session && *group < 0) {
        *group = 0;
    }

    // Allocate before spawning so a successful fork always has an owner.
    CPython_Subprocess *child = calloc(1, sizeof(*child));
    if (child == NULL) {
        PyErr_NoMemory();
        return NULL;
    }

    child->input = observe_pipe(input);
    child->output = observe_pipe(output);
    child->error = observe_pipe(error);
    return child;
}

void
CPython_RegisterSubprocess(CPython_Subprocess *child, pid_t pid)
{
    if (pid <= 0) {
        free(child);
        return;
    }

    child->pid = pid;
    CPython_Subprocesses *scope = CPython_CurrentSubprocesses();

    pthread_mutex_lock(&scope->lock);
    child->next = scope->children;
    scope->children = child;

    // Stop can race with the spawn between preparation and registration.
    if (scope->stopping) {
        stop_child(pid);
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
    (void)kill(-pid, SIGKILL);
    pid_t result = waitpid(pid, status, WNOHANG);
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
    siginfo_t info;
    if (peek_child(pid, options, &info) < 0) {
        int error = errno;
        if (error == ECHILD) {
            forget_child(scope, pid);
        }
        errno = error;
        return -1;
    }

    return info.si_pid == 0 ? 0 : reap_exited_child(scope, pid, status);
}

pid_t
CPython_WaitSubprocess(pid_t pid, int *status, int options)
{
    CPython_Subprocesses *scope = CPython_CurrentSubprocesses();
    if (can_wait_for_exit(scope, pid, options)) {
        return wait_for_child(scope, pid, status, options);
    }

    pid_t result = waitpid(pid, status, options);
    if (scope != NULL && result > 0 && (WIFEXITED(*status) || WIFSIGNALED(*status))) {
        forget_child(scope, result);
    }
    return result;
}

static bool
child_is_running(pid_t pid)
{
    siginfo_t info;
    int result;
    do {
        result = peek_child(pid, WNOHANG, &info);
    } while (result < 0 && errno == EINTR);
    return result == 0 && info.si_pid == 0;
}

bool
CPython_SubprocessesHaveOpenPipes(CPython_Subprocesses *scope)
{
    for (CPython_Subprocess *child = scope->children; child != NULL; child = child->next) {
        if (child_has_open_pipe(child) && child_is_running(child->pid)) {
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
