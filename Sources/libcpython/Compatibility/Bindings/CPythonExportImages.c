#include "CPythonExportImages.h"

#if defined(__APPLE__) && defined(__MACH__)
#include <mach-o/dyld.h>
#include <mach-o/getsect.h>
#include <mach-o/loader.h>
#include <pthread.h>

#include "SwiftPython/CPythonExports.h"

#if defined(__has_feature)
#if __has_feature(address_sanitizer)
#include <sanitizer/asan_interface.h>
#define SWIFT_PYTHON_ASAN 1
#endif
#endif

#ifndef SWIFT_PYTHON_ASAN
#define SWIFT_PYTHON_ASAN 0
#endif

typedef struct {
    const CPython_ExportRegistration *records;
    size_t count;
} ExportSection;

static ExportSection
export_section(const struct mach_header *header)
{
    if (header == NULL || header->magic != MH_MAGIC_64) {
        return (ExportSection){0};
    }

    unsigned long size = 0;
    const CPython_ExportRegistration *records = (const void *)getsectiondata(
        (const struct mach_header_64 *)header, "__DATA", "__pyexports", &size);
    if (records == NULL || size % sizeof(*records) != 0 ||
        (uintptr_t)records % _Alignof(CPython_ExportRegistration) != 0) {
        return (ExportSection){0};
    }
    return (ExportSection){.records = records, .count = size / sizeof(*records)};
}

static void
discover_image(const struct mach_header *header, intptr_t slide)
{
    (void)slide;
    ExportSection section = export_section(header);

    for (size_t i = 0; i < section.count; ++i) {
        const CPython_ExportRegistration *record = &section.records[i];
#if SWIFT_PYTHON_ASAN
        // ASan inserts redzones between section globals. Those bytes are not records.
        if (__asan_region_is_poisoned((void *)record, sizeof(*record)) != NULL) {
            continue;
        }
#endif
        if (*record != NULL) {
            CPython_RegisterExport(*record);
        }
    }
}

static void
observe_images(void)
{
    // dyld also visits images that are already loaded.
    _dyld_register_func_for_add_image(discover_image);
}
#endif

void
CPython_ObserveExportImages(void)
{
#if defined(__APPLE__) && defined(__MACH__)
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, observe_images);
#endif
}
