#ifndef SWIFT_PYTHON_CPYTHON_INTERNAL_H
#define SWIFT_PYTHON_CPYTHON_INTERNAL_H

/* Shared by implementation files only. Keep private helpers out of the client ABI. */
#if defined(__GNUC__)
#define CPYTHON_INTERNAL __attribute__((visibility("hidden")))
#else
#define CPYTHON_INTERNAL
#endif

#endif /* SWIFT_PYTHON_CPYTHON_INTERNAL_H */
