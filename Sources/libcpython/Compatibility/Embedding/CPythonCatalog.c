#include "CPythonCatalog.h"

#include <stdlib.h>
#include <string.h>

static int
compare_module_name(const void *key, const void *item)
{
    const CPythonEmbeddedModule *module = item;
    return strcmp(key, module->name);
}

const CPythonEmbeddedModule *
CPython_FindModule(const char *name)
{
    return bsearch(name, CPythonEmbeddedModules, CPythonEmbeddedModuleCount,
                   sizeof(CPythonEmbeddedModules[0]), compare_module_name);
}

static int
compare_resource_path(const void *key, const void *item)
{
    const CPythonEmbeddedResource *resource = item;
    return strcmp(key, resource->path);
}

const CPythonEmbeddedResource *
CPython_FindResource(const char *path)
{
    return bsearch(path, CPythonEmbeddedResources, CPythonEmbeddedResourceCount,
                   sizeof(CPythonEmbeddedResources[0]), compare_resource_path);
}

// Include the separator so a sibling with the same prefix falls outside the directory range.
static int
compare_directory(const char *entry, const char *path, size_t length)
{
    if (length == 0) {
        return 0;
    }
    int order = strncmp(entry, path, length);
    return order == 0 ? (unsigned char)entry[length] - '/' : order;
}

static size_t
directory_lower_bound(const char *path, size_t length)
{
    size_t lower = 0;
    size_t upper = CPythonEmbeddedResourceCount;
    while (lower < upper) {
        size_t middle = lower + (upper - lower) / 2;
        if (compare_directory(CPythonEmbeddedResources[middle].path, path, length) < 0) {
            lower = middle + 1;
        } else {
            upper = middle;
        }
    }
    return lower;
}

static bool
resource_is_in_directory(size_t index, const char *path, size_t length)
{
    return index < CPythonEmbeddedResourceCount &&
           compare_directory(CPythonEmbeddedResources[index].path, path, length) == 0;
}

bool
CPython_IsResourceDirectory(const char *path)
{
    size_t length = strlen(path);
    return resource_is_in_directory(directory_lower_bound(path, length), path, length);
}

static inline size_t
child_name_length(const char *path)
{
    const char *slash = strchr(path, '/');
    return slash == NULL ? strlen(path) : (size_t)(slash - path);
}

int
CPython_VisitResourceChildren(const char *path, void *context, CPython_ResourceVisitor visit)
{
    size_t length = strlen(path);
    // The root has no leading slash in the embedded resource table.
    size_t prefix = length + (length != 0);

    const char *last = NULL;
    size_t last_size = 0;

    for (size_t index = directory_lower_bound(path, length);
         resource_is_in_directory(index, path, length); index++) {
        const char *child = CPythonEmbeddedResources[index].path + prefix;
        size_t size = child_name_length(child);

        // Sorted paths place all descendants of a directory next to one another.
        if (last != NULL && size == last_size && strncmp(last, child, size) == 0) {
            continue;
        }

        int result = visit(context, child, size);
        if (result != 0) {
            return result;
        }
        last = child;
        last_size = size;
    }
    return 0;
}
