#include "pythontestsupport.h"
#include <SwiftPython/CPythonExports.h>

typedef struct {
    int initial;
    int deferred;
} Records;

static const char initial_record = 'A';
static const char deferred_record = 'B';

static void
collect(void *context, const void *record)
{
    // Ignore providers emitted by Swift macros in the same test executable.
    Records *records = context;
    if (record == &initial_record) {
        records->initial++;
    } else if (record == &deferred_record) {
        records->deferred++;
    }
}

static void
deferred(void *context, CPython_ExportConsumer consume)
{
    consume(context, &deferred_record);
}

static void
initial(void *context, CPython_ExportConsumer consume)
{
    CPython_RegisterExport(deferred);
    consume(context, &initial_record);
}

int
CPython_CheckExportSnapshot(void)
{
    CPython_RegisterExport(initial);

    Records first = {0};
    CPython_DiscoverExports(&first, collect);
    Records second = {0};
    CPython_DiscoverExports(&second, collect);

    return first.initial == 1 && first.deferred == 0 && second.initial == 1 && second.deferred == 1;
}
