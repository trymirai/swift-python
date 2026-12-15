#include "CPythonCertificates.h"

#ifdef __APPLE__
static SecCertificateRef
copy_sec_certificate(X509 *certificate)
{
    int size = i2d_X509(certificate, NULL);
    if (size <= 0) {
        return NULL;
    }

    CFMutableDataRef data = CFDataCreateMutable(NULL, size);
    if (data == NULL) {
        return NULL;
    }

    // OpenSSL writes the DER directly into Core Foundation's storage.
    CFDataSetLength(data, size);
    unsigned char *bytes = CFDataGetMutableBytePtr(data);
    SecCertificateRef result = NULL;
    if (i2d_X509(certificate, &bytes) == size) {
        result = SecCertificateCreateWithData(NULL, data);
    }
    CFRelease(data);
    return result;
}

static int
append_sec_certificate(CFMutableArrayRef certificates, X509 *certificate)
{
    SecCertificateRef value = copy_sec_certificate(certificate);
    if (value == NULL) {
        return 0;
    }
    CFArrayAppendValue(certificates, value);
    CFRelease(value);
    return 1;
}

CFArrayRef
CPython_CopySecChain(X509_STORE_CTX *context, X509 *leaf)
{
    CFMutableArrayRef certificates = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    if (certificates == NULL) {
        return NULL;
    }
    if (!append_sec_certificate(certificates, leaf)) {
        goto failed;
    }

    STACK_OF(X509) *untrusted = X509_STORE_CTX_get0_untrusted(context);
    for (int index = 0; index < sk_X509_num(untrusted); index++) {
        // A TLS peer's untrusted chain can include the same leaf.
        X509 *certificate = sk_X509_value(untrusted, index);
        if (certificate != leaf && !append_sec_certificate(certificates, certificate)) {
            goto failed;
        }
    }
    return certificates;

failed:
    CFRelease(certificates);
    return NULL;
}

STACK_OF(X509) * CPython_CopyX509Chain(CFArrayRef certificates, CFIndex first, CFIndex end)
{
    STACK_OF(X509) *result = sk_X509_new_null();
    if (result == NULL) {
        return NULL;
    }
    for (CFIndex index = first; index < end; index++) {
        X509 *certificate = CPython_CopyX509Certificate(
            (SecCertificateRef)CFArrayGetValueAtIndex(certificates, index));
        if (certificate == NULL || !sk_X509_push(result, certificate)) {
            X509_free(certificate);
            sk_X509_pop_free(result, X509_free);
            return NULL;
        }
    }
    return result;
}
#endif
