#ifndef SWIFT_PYTHON_CPYTHON_IO_H
#define SWIFT_PYTHON_CPYTHON_IO_H

#include "CPythonBase.h"

#include <sys/types.h>

CPYTHON_BEGIN_DECLS

/* Return zero or an errno value. After a swap the caller owns the old tree at staged. */
int CPython_PublishDirectory(const char *_Nonnull staged, const char *_Nonnull destination);

/* The caller owns both close-on-exec descriptors on success. */
int CPython_NewPipe(int *_Nonnull reader, int *_Nonnull writer);

#ifdef __linux__
/* Preserve the calling thread's SIGPIPE mask and any preexisting pending signal. */
ssize_t CPython_WriteFileDescriptor(int fd, const void *_Nonnull data, size_t size);
#endif

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_IO_H */
