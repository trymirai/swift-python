#ifndef SWIFT_PYTHON_CPYTHON_SOCKET_H
#define SWIFT_PYTHON_CPYTHON_SOCKET_H

#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

/* Called by the socket and TLS modules with the GIL held. Timeout is in nanoseconds.
 * Returns 0 on readiness, 1 on timeout, or -1 with an exception on failure. */
int CPython_WaitForSocket(int fd, bool writing, int64_t timeout);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_SOCKET_H */
