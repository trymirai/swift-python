#include "CPythonChild.h"

#include <errno.h>
#include <signal.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static inline CPython_ChildPipe
observe_pipe(int fd)
{
    struct stat info;
    if (fd < 0 || fstat(fd, &info) != 0 || !S_ISFIFO(info.st_mode)) {
        return (CPython_ChildPipe){.fd = -1};
    }
    return (CPython_ChildPipe){fd, info.st_dev, info.st_ino};
}

static inline bool
pipe_is_open(const CPython_ChildPipe *pipe)
{
    // A later open may have reused the descriptor number.
    struct stat info;
    return pipe->fd >= 0 && fstat(pipe->fd, &info) == 0 && info.st_dev == pipe->device &&
           info.st_ino == pipe->inode;
}

CPython_ChildPipes
CPython_ObserveChildPipes(int input, int output, int error)
{
    return (CPython_ChildPipes){
        .input = observe_pipe(input),
        .output = observe_pipe(output),
        .error = observe_pipe(error),
    };
}

pid_t
CPython_PeekChildExit(pid_t pid, int options)
{
    // Keep the leader's PID reserved until the final group signal and reap.
    siginfo_t info = {0};
    if (waitid(P_PID, (id_t)pid, &info, WEXITED | WNOWAIT | options) < 0) {
        return -1;
    }
    return info.si_pid;
}

bool
CPython_ChildHasOpenPipes(pid_t pid, const CPython_ChildPipes *pipes)
{
    if (!pipe_is_open(&pipes->input) && !pipe_is_open(&pipes->output) &&
        !pipe_is_open(&pipes->error)) {
        return false;
    }

    pid_t result;
    do {
        result = CPython_PeekChildExit(pid, WNOHANG);
    } while (result < 0 && errno == EINTR);
    return result == 0;
}

void
CPython_StopChild(pid_t pid)
{
    // A native wait outside Popen may already have reaped this child.
    if (CPython_PeekChildExit(pid, WNOHANG) < 0 && errno == ECHILD) {
        return;
    }

    // Cancellation can arrive before the child establishes its process group.
    (void)kill(pid, SIGKILL);
    (void)kill(-pid, SIGKILL);
}

pid_t
CPython_ReapChildGroup(pid_t pid, int *status)
{
    (void)kill(-pid, SIGKILL);
    return waitpid(pid, status, WNOHANG);
}
