#include "CPythonSystemTrust.h"
#include "CPythonCertificates.h"

#ifdef __APPLE__
#include <stdlib.h>

static inline SecPolicyRef
create_verification_policy(X509_STORE_CTX *context)
{
    SSL *connection = X509_STORE_CTX_get_ex_data(context, SSL_get_ex_data_X509_STORE_CTX_idx());
    if (connection == NULL) {
        return SecPolicyCreateBasicX509();
    }

    // OpenSSL checks the hostname when it verifies the chain chosen by Security.
    return SecPolicyCreateSSL(!SSL_is_server(connection), NULL);
}

static SecTrustRef
create_system_trust(X509_STORE_CTX *context, X509 *leaf)
{
    CFArrayRef certificates = CPython_CopySecChain(context, leaf);
    if (certificates == NULL) {
        return NULL;
    }

    SecPolicyRef policy = create_verification_policy(context);
    if (policy == NULL) {
        CFRelease(certificates);
        return NULL;
    }

    SecTrustRef trust = NULL;
    OSStatus status = SecTrustCreateWithCertificates(certificates, policy, &trust);
    if (status != errSecSuccess && trust != NULL) {
        CFRelease(trust);
        trust = NULL;
    }
    CFRelease(policy);
    CFRelease(certificates);
    return trust;
}

static int
verify_with_temporary_chain(X509_STORE_CTX *context, STACK_OF(X509) * anchors,
                            STACK_OF(X509) * intermediates)
{
    // OpenSSL applies the caller's verification parameters to the path chosen by Security.
    STACK_OF(X509) *original = X509_STORE_CTX_get0_untrusted(context);
    X509_STORE_CTX_set0_untrusted(context, intermediates);
    X509_STORE_CTX_set0_trusted_stack(context, anchors);
    int result = X509_verify_cert(context);

    X509_STORE_CTX_set0_trusted_stack(context, NULL);
    X509_STORE_CTX_set0_untrusted(context, original);
    return result;
}

// Consumes the verified chain once the OpenSSL stacks have been copied.
static int
verify_system_chain(X509_STORE_CTX *context, CFArrayRef chain, CFIndex count)
{
    STACK_OF(X509) *anchors = CPython_CopyX509Chain(chain, count - 1, count);
    STACK_OF(X509) *intermediates = CPython_CopyX509Chain(chain, 1, count - 1);
    CFRelease(chain);

    int result = 0;
    if (anchors == NULL || intermediates == NULL) {
        X509_STORE_CTX_set_error(context, X509_V_ERR_OUT_OF_MEM);
    } else {
        result = verify_with_temporary_chain(context, anchors, intermediates);
    }

    sk_X509_pop_free(intermediates, X509_free);
    sk_X509_pop_free(anchors, X509_free);
    return result;
}

// Consumes the SecTrust reference even when system verification cannot supply a chain.
static int
verify_with_system_policy(X509_STORE_CTX *context, SecTrustRef trust)
{
    // Limit verification to the peer chain and the system cache.
    OSStatus status = SecTrustSetNetworkFetchAllowed(trust, false);
    X509_VERIFY_PARAM *parameters = X509_STORE_CTX_get0_param(context);
    if (status == errSecSuccess &&
        (X509_VERIFY_PARAM_get_flags(parameters) & X509_V_FLAG_USE_CHECK_TIME) != 0) {
        CFAbsoluteTime time = (CFAbsoluteTime)X509_VERIFY_PARAM_get_time(parameters) -
                              kCFAbsoluteTimeIntervalSince1970;
        CFDateRef date = CFDateCreate(NULL, time);
        if (date == NULL) {
            CFRelease(trust);
            X509_STORE_CTX_set_error(context, X509_V_ERR_OUT_OF_MEM);
            return 0;
        }
        status = SecTrustSetVerifyDate(trust, date);
        CFRelease(date);
    }

    CFArrayRef chain = NULL;
    if (status == errSecSuccess && SecTrustEvaluateWithError(trust, NULL)) {
        chain = SecTrustCopyCertificateChain(trust);
    }
    CFRelease(trust);

    CFIndex count = chain == NULL ? 0 : CFArrayGetCount(chain);
    if (count == 0) {
        if (chain != NULL) {
            CFRelease(chain);
        }
        // This store contains only explicitly loaded CAs. Apple's roots stay in Security.
        return X509_verify_cert(context);
    }

    return verify_system_chain(context, chain, count);
}

int
CPython_VerifySystemTrust(X509_STORE_CTX *context, void *argument)
{
    (void)argument;
    X509 *leaf = X509_STORE_CTX_get0_cert(context);
    if (leaf == NULL) {
        return X509_verify_cert(context);
    }

    SecTrustRef trust = create_system_trust(context, leaf);
    if (trust == NULL) {
        X509_STORE_CTX_set_error(context, X509_V_ERR_UNSPECIFIED);
        return 0;
    }
    return verify_with_system_policy(context, trust);
}

int
CPython_SetDefaultVerifyPaths(SSL_CTX *context)
{
    SSL_CTX_set_cert_verify_callback(context, NULL, NULL);
    if (getenv(X509_get_default_cert_file_env()) != NULL ||
        getenv(X509_get_default_cert_dir_env()) != NULL) {
        return SSL_CTX_set_default_verify_paths(context);
    }
    SSL_CTX_set_cert_verify_callback(context, CPython_VerifySystemTrust, NULL);
    return 1;
}
#endif
