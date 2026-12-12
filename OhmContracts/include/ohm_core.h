#ifndef OHM_CORE_H
#define OHM_CORE_H

/* Experimental ABI v1. Implementation: OhmKernel/src/OhmKernel.Native.
 * All strings/messages are length-delimited UTF-8, not NUL-terminated.
 * No caller may unload the Native AOT library before process exit.
 */
#include <stddef.h>
#include <stdint.h>

#if defined(_WIN32)
#  if defined(OHM_CORE_BUILD)
#    define OHM_API __declspec(dllexport)
#  else
#    define OHM_API __declspec(dllimport)
#  endif
#  define OHM_CALL __cdecl
#else
#  define OHM_API __attribute__((visibility("default")))
#  define OHM_CALL
#endif

#ifdef __cplusplus
extern "C" {
#endif

#define OHM_ABI_VERSION 1u

typedef int32_t ohm_status_t;

#define OHM_OK                ((ohm_status_t)0)
#define OHM_EMPTY             ((ohm_status_t)1)
#define OHM_BUFFER_TOO_SMALL  ((ohm_status_t)2)
#define OHM_TIMEOUT           ((ohm_status_t)3)
#define OHM_STOPPED           ((ohm_status_t)4)
#define OHM_BUSY              ((ohm_status_t)5)
#define OHM_INVALID_ARGUMENT  ((ohm_status_t)-1)
#define OHM_VERSION_MISMATCH  ((ohm_status_t)-2)
#define OHM_INVALID_STATE     ((ohm_status_t)-3)
#define OHM_INVALID_HANDLE    ((ohm_status_t)-4)
#define OHM_INVALID_MESSAGE   ((ohm_status_t)-5)
#define OHM_INTERNAL_ERROR    ((ohm_status_t)-6)
#define OHM_LIMIT_EXCEEDED    ((ohm_status_t)-7)
/* A durable save to the app's session file failed; nothing was published. */
#define OHM_STORAGE_FAILED    ((ohm_status_t)-8)

/* Returns the ABI major supported by this image. */
OHM_API uint32_t OHM_CALL ohm_core_abi_version(void);

#ifdef __cplusplus
} /* extern "C" */
#endif
#endif /* OHM_CORE_H */
