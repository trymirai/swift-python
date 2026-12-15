#ifndef SWIFT_PYTHON_CPYTHON_CATALOG_H
#define SWIFT_PYTHON_CPYTHON_CATALOG_H

#include "CPythonEmbeddedData.h"
#include "CPythonInternal.h"
#include <stdbool.h>

/* Lookups borrow immutable records from the generated tables. */
CPYTHON_INTERNAL const CPythonEmbeddedModule *CPython_FindModule(const char *name);
CPYTHON_INTERNAL const CPythonEmbeddedResource *CPython_FindResource(const char *path);
CPYTHON_INTERNAL bool CPython_IsResourceDirectory(const char *path);

/* The name is a slice of a path. Stop and propagate the first nonzero visitor result. */
typedef int (*CPython_ResourceVisitor)(void *context, const char *name, size_t length);
CPYTHON_INTERNAL int CPython_VisitResourceChildren(const char *path, void *context,
                                                   CPython_ResourceVisitor visit);

#endif /* SWIFT_PYTHON_CPYTHON_CATALOG_H */
