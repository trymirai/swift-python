#ifndef SWIFT_PYTHON_CPYTHON_EMBEDDED_DATA_H
#define SWIFT_PYTHON_CPYTHON_EMBEDDED_DATA_H

#include <stddef.h>

struct _frozen;
extern const struct _frozen *const CPythonEmbeddedFrozenModules;

/* CPythonBuild writes UTF-8 names and paths sorted in strcmp order. */
typedef struct {
    const char *name;
    const char *path;
    int is_package;
} CPythonEmbeddedModule;

typedef struct {
    const char *path;

    /* The catalog owns these bytes for the process lifetime. */
    const unsigned char *bytes;
    size_t size;
} CPythonEmbeddedResource;

extern const CPythonEmbeddedModule CPythonEmbeddedModules[];
extern const size_t CPythonEmbeddedModuleCount;

extern const CPythonEmbeddedResource CPythonEmbeddedResources[];
extern const size_t CPythonEmbeddedResourceCount;

#endif /* SWIFT_PYTHON_CPYTHON_EMBEDDED_DATA_H */
