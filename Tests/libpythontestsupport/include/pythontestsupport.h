#ifndef SWIFT_PYTHON_LIBPYTHONTESTSUPPORT_H
#define SWIFT_PYTHON_LIBPYTHONTESTSUPPORT_H

#ifdef __cplusplus
extern "C" {
#endif

/* Run in a fresh process. Registrations last until process exit. */
int CPython_CheckExportSnapshot(void);

/* macOS-only integration check against the current system root store. */
int CPython_CheckSystemTrust(void);

int CPython_FailOnOpenSSLCleanup(void);

#ifdef __cplusplus
}
#endif

#endif /* SWIFT_PYTHON_LIBPYTHONTESTSUPPORT_H */
