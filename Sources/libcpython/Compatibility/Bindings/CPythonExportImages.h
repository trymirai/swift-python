#ifndef SWIFT_PYTHON_CPYTHON_EXPORT_IMAGES_H
#define SWIFT_PYTHON_CPYTHON_EXPORT_IMAGES_H

#include "CPythonInternal.h"

/* Register existing and future Mach-O images once per process.
 * ELF constructors register their providers directly. */
CPYTHON_INTERNAL void CPython_ObserveExportImages(void);

#endif /* SWIFT_PYTHON_CPYTHON_EXPORT_IMAGES_H */
