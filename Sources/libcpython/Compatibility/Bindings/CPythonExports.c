#include "SwiftPython/CPythonExports.h"
#include "CPythonExportImages.h"

#include <pthread.h>
#include <stdlib.h>

typedef struct ExportNode {
    CPython_ExportRegistration registration;
    const struct ExportNode *next;
} ExportNode;

static pthread_mutex_t export_lock = PTHREAD_MUTEX_INITIALIZER;
static const ExportNode *exports;

void
CPython_RegisterExport(CPython_ExportRegistration registration)
{
    ExportNode *node = malloc(sizeof(*node));
    if (node == NULL) {
        abort();
    }
    node->registration = registration;

    pthread_mutex_lock(&export_lock);
    node->next = exports;
    exports = node;
    pthread_mutex_unlock(&export_lock);
}

void
CPython_DiscoverExports(void *collector, CPython_ExportConsumer consume)
{
    CPython_ObserveExportImages();

    // Registration only prepends immutable, process-lifetime nodes. Capturing the head
    // fixes the entire snapshot even if a Swift callback registers another image.
    pthread_mutex_lock(&export_lock);
    const ExportNode *snapshot = exports;
    pthread_mutex_unlock(&export_lock);

    for (const ExportNode *node = snapshot; node != NULL; node = node->next) {
        node->registration(collector, consume);
    }
}
