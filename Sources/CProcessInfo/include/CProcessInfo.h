#pragma once

#include <bootstrap.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/types.h>
#include <xpc/xpc.h>
#include "IrnBruHelperRequirement.h"

kern_return_t av_service_lookup_status(const char *service);

// Binds a received message to the kernel execution, not merely a reusable PID.
bool av_xpc_message_matches_execution(xpc_object_t message, pid_t pid, int version,
                                     uid_t uid, uint32_t session);

#ifndef PROC_PIDPATHINFO_MAXSIZE
#define PROC_PIDPATHINFO_MAXSIZE 4096
#endif

typedef struct {
    pid_t pid;
    pid_t ppid;
    pid_t sid;
    uint64_t start_usec;
    int pidversion;
    uid_t euid;
    uint32_t audit_session_id;
    char path[PROC_PIDPATHINFO_MAXSIZE];
} AVProcessIdentity;

bool av_original_parent_tracking_available(void);
bool av_original_parent_identity(const AVProcessIdentity *child, AVProcessIdentity *parent_out);
// Verifies both execution links and endpoint UID/session. Caller must verify the live
// Apple signature of /usr/bin/login at child->ppid before using the returned parent.
bool av_original_login_parent_identity(const AVProcessIdentity *child, AVProcessIdentity *parent_out);
bool av_socket_peer_identity(int fd, AVProcessIdentity *identity_out);
ssize_t av_process_arguments_data(pid_t pid, char *out, size_t out_len);
bool av_process_cwd(pid_t pid, char *out, size_t out_len);
bool av_peer_pid(int fd, pid_t *pid_out);
bool av_signing_process_identity(pid_t pid, AVProcessIdentity *identity_out);
bool av_process_identity(pid_t pid, AVProcessIdentity *identity_out);
bool av_process_arguments(pid_t pid, char *out, size_t out_len);
typedef enum { AV_ENV_UNAVAILABLE, AV_ENV_ABSENT, AV_ENV_PRESENT } AVEnvironmentResult;
AVEnvironmentResult av_process_environment_value(pid_t pid, const char *key, char *out, size_t out_len);

// A negative prefilter only; eligible processes still require full live verification.
typedef enum {
    AV_PROCESS_SIGNING_UNAVAILABLE,
    AV_PROCESS_SIGNING_INVALID,
    AV_PROCESS_SIGNING_UNTRUSTED,
    AV_PROCESS_SIGNING_CANDIDATE
} AVProcessSigningStatus;
AVProcessSigningStatus av_process_signing_status(pid_t pid);

// Kernel signing identifier for rejecting reserved identities, never for granting authority.
bool av_process_signing_identifier(pid_t pid, char *out, size_t out_len);

// Fresh kernel evidence; callers must validate the signature and bind the execution.
typedef struct {
    uint32_t flags;
    int64_t offset;
    uint8_t cdhash[20];
} AVProcessSigningEvidence;
bool av_process_signing_evidence(pid_t pid, AVProcessSigningEvidence *out);

// Advisory update scheduling only. -1 means enumeration failed; 0 is NOT an exec barrier.
int av_process_running_under(const char *directory);

// Signed CLI only: child starts suspended, reading the reviewed script from fd 3.
int av_spawn_script(const char *interpreter, char *const argv[], char *const envp[], int script_fd, pid_t *pid);

#include "AVPackageWorker.h"
