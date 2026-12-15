#include "SwiftPython/CPythonIO.h"

#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#ifdef __linux__
#include <pthread.h>
#include <signal.h>
#include <sys/stat.h>
#include <time.h>
#endif

int
CPython_NewPipe(int *reader, int *writer)
{
    int descriptors[2];
    if (pipe(descriptors) != 0) {
        return errno;
    }

    if (fcntl(descriptors[0], F_SETFD, FD_CLOEXEC) != 0 ||
        fcntl(descriptors[1], F_SETFD, FD_CLOEXEC) != 0) {
        int error = errno;
        close(descriptors[0]);
        close(descriptors[1]);
        return error;
    }

    *reader = descriptors[0];
    *writer = descriptors[1];
    return 0;
}

#ifdef __linux__
static void
consume_sigpipe(const sigset_t *blocked)
{
    const struct timespec no_wait = {0};
    int received;
    do {
        received = sigtimedwait(blocked, NULL, &no_wait);
    } while (received < 0 && errno == EINTR);
}

static ssize_t
write_pipe(int fd, const void *data, size_t size, const sigset_t *blocked)
{
    sigset_t pending;
    if (sigpending(&pending) < 0) {
        return -1;
    }

    ssize_t written = write(fd, data, size);
    int error = errno;

    // Linux can signal even after a partial write. Preserve a signal that was already pending.
    bool may_have_sigpipe = written < 0 ? error == EPIPE : (size_t)written < size;
    if (may_have_sigpipe && sigismember(&pending, SIGPIPE) == 0) {
        consume_sigpipe(blocked);
    }
    errno = error;
    return written;
}

ssize_t
CPython_WriteFileDescriptor(int fd, const void *data, size_t size)
{
    struct stat info;
    if (fstat(fd, &info) < 0 || !S_ISFIFO(info.st_mode)) {
        return write(fd, data, size);
    }

    // Limit the signal mask to this write on the calling thread.
    sigset_t blocked, previous;
    sigemptyset(&blocked);
    sigaddset(&blocked, SIGPIPE);

    int error = pthread_sigmask(SIG_BLOCK, &blocked, &previous);
    if (error != 0) {
        errno = error;
        return -1;
    }

    ssize_t written = write_pipe(fd, data, size, &blocked);
    error = errno;

    (void)pthread_sigmask(SIG_SETMASK, &previous, NULL);
    errno = error;
    return written;
}
#endif
