#include "SwiftPython/CPythonIO.h"

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <unistd.h>
#ifdef __linux__
#include <sys/syscall.h>
#endif

static inline int
exchange_directories(const char *staged, const char *destination)
{
#ifdef __APPLE__
    return renamex_np(staged, destination, RENAME_SWAP) == 0 ? 0 : errno;
#elif defined(__linux__) && defined(SYS_renameat2)
    const unsigned exchange = 2; // RENAME_EXCHANGE
    long status = syscall(SYS_renameat2, AT_FDCWD, staged, AT_FDCWD, destination, exchange);
    return status == 0 ? 0 : errno;
#else
    return ENOTSUP;
#endif
}

int
CPython_PublishDirectory(const char *staged, const char *destination)
{
    if (rename(staged, destination) == 0) {
        return 0;
    }
    if (errno != EEXIST && errno != ENOTEMPTY) {
        return errno;
    }

    // A nonempty destination must remain visible throughout the exchange.
    return exchange_directories(staged, destination);
}
