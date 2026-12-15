#ifndef SWIFT_PYTHON_CPYTHON_PEER_H
#define SWIFT_PYTHON_CPYTHON_PEER_H

#include <Python.h>
#include "CPythonBase.h"

CPYTHON_BEGIN_DECLS

typedef void (*CPython_PeerDestroy)(void *_Nonnull value);

/* Takes ownership of value even if creating the capsule fails. */
PyObject *_Nullable CPython_NewPeer(void *_Nonnull value, CPython_PeerDestroy _Nonnull destroy);

/* The borrowed value remains valid while the caller holds the capsule. */
void *_Nullable CPython_GetPeer(PyObject *_Nonnull capsule);

CPYTHON_END_DECLS

#endif /* SWIFT_PYTHON_CPYTHON_PEER_H */
