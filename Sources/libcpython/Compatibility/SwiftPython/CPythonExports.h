#ifndef SWIFT_PYTHON_CPYTHON_EXPORTS_H
#define SWIFT_PYTHON_CPYTHON_EXPORTS_H

#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

typedef void (*CPython_ExportConsumer)(void *_Nonnull collector, const void *_Nonnull record);
typedef void (*CPython_ExportRegistration)(void *_Nonnull collector,
                                           CPython_ExportConsumer _Nonnull consume);

/* Registrations live for the process. Discovery visits a snapshot without holding a lock. */
void CPython_RegisterExport(CPython_ExportRegistration _Nonnull registration);
void CPython_DiscoverExports(void *_Nonnull collector, CPython_ExportConsumer _Nonnull consume);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_EXPORTS_H */
