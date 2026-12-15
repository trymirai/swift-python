#ifndef SWIFT_PYTHON_CPYTHON_SYSTEM_TRUST_H
#define SWIFT_PYTHON_CPYTHON_SYSTEM_TRUST_H

#ifdef __APPLE__
#include "SwiftPython/CPythonBase.h"
#include <openssl/ssl.h>

CPYTHON_BEGIN_DECLS

/* Explicit SSL_CERT_FILE or SSL_CERT_DIR settings keep OpenSSL's normal behavior. */
int CPython_SetDefaultVerifyPaths(SSL_CTX *context);

/* The context is borrowed for one verification. Reinitialize it before reuse. */
int CPython_VerifySystemTrust(X509_STORE_CTX *context, void *argument);

CPYTHON_END_DECLS
#endif

#endif /* SWIFT_PYTHON_CPYTHON_SYSTEM_TRUST_H */
