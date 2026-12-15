#ifndef SWIFT_PYTHON_CPYTHON_BASE_H
#define SWIFT_PYTHON_CPYTHON_BASE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
#define CPYTHON_BEGIN_DECLS extern "C" {
#define CPYTHON_END_DECLS }
#else
#define CPYTHON_BEGIN_DECLS
#define CPYTHON_END_DECLS
#endif

#endif /* SWIFT_PYTHON_CPYTHON_BASE_H */
