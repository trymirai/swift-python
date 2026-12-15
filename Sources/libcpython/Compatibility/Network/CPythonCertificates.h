#ifndef SWIFT_PYTHON_CPYTHON_CERTIFICATES_H
#define SWIFT_PYTHON_CPYTHON_CERTIFICATES_H

#ifdef __APPLE__
#include "../CPythonInternal.h"
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <openssl/x509_vfy.h>

/* The caller owns the decoded certificate and releases it with X509_free. */
static inline X509 *
CPython_CopyX509Certificate(SecCertificateRef certificate)
{
    CFDataRef data = SecCertificateCopyData(certificate);
    if (data == NULL) {
        return NULL;
    }

    const unsigned char *bytes = CFDataGetBytePtr(data);
    X509 *result = d2i_X509(NULL, &bytes, CFDataGetLength(data));
    CFRelease(data);
    return result;
}

/* Release these copies with CFRelease and sk_X509_pop_free respectively. */
CPYTHON_INTERNAL CFArrayRef CPython_CopySecChain(X509_STORE_CTX *context, X509 *leaf);
CPYTHON_INTERNAL STACK_OF(X509) *
    CPython_CopyX509Chain(CFArrayRef certificates, CFIndex first, CFIndex end);
#endif

#endif /* SWIFT_PYTHON_CPYTHON_CERTIFICATES_H */
