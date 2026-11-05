# Stage four: running-tool enforcement proof

Historical investigation, superseded by [immutable-generation updates](adr/0016-immutable-generation-updates.md). Endpoint Security is not being pursued for updates; no entitlement request is needed.

Status: investigation, not an enabled update implementation. November 5, 2026.
ADR 0014 remains in force: no updates or removal, even when a process scan is
empty. No production installer, installed tool, launch service or policy was
changed during this investigation.

## Requirement

Refuse mutation while a managed tool is running and exclude launches racing the
mutation. Serializing installers only excludes competing installers. A process
scan alone does not establish that no exec is already in flight. Keeping old
generations makes switching safer but does not satisfy the agreed refusal rule.
A cooperative launcher was previously declined and is not introduced here.

## Reproducible counterexamples

Run `python3 scripts/probe-execution-barrier.py`. The probe builds separate tiny
fixtures in a temporary directory and signs them with Developer ID and Hardened
Runtime. It never writes executable bytes after signing and never touches
`/opt/av`. `AV5_SIGNING_IDENTITY` overrides the signing identity.

Observed on this machine: macOS **27.0.1**, Darwin **27.0.0**. The Xcode SDK
version is not the running OS version.

| Candidate | Observation | Conclusion |
| --- | --- | --- |
| Exclusive `flock` held over an executable | Direct execution exits successfully | Advisory installer locks cannot exclude exec |
| Hold an `O_WRONLY` descriptor, then execute | Child terminated with SIGKILL | Not a usable lock; must not turn normal launches into killed processes |
| Open an already-running signed executable for writing | Open succeeds | A write-open does not atomically refuse because the tool is running |
| `F_SETLEASE` write lease | `EPERM` | Unavailable to this ordinary Developer ID client; no execution-exclusion claim |

These are counterexamples, not a proof that every possible macOS mechanism is
unsuitable. The writable-open result is deliberately not described as a safe
barrier or attributed to a particular subsystem without further evidence.

Apple's published XNU source has its write-count check in `exec_check_permissions`
under `#if 0`. Its lease implementation requires
`com.apple.private.vfs.file-leases`. Root alone is not that entitlement. Source
review supports the investigation but does not substitute for the observed OS.

## Endpoint Security candidate

The installed SDK exposes two macOS 27 APIs relevant to a prototype:

- `es_set_deadline_miss_mode(..., ES_DEADLINE_MISS_MODE_FAIL_CLOSED)` denies
  authorization events on missed deadlines, including full-queue drops.
- `es_new_descendants_client` covers only the caller's descendant subtree.
  That is insufficient for users executing `/opt/av/av5/bin/gh` from arbitrary
  terminals and agents, unless we reintroduce the declined launch wrapper.

A system-wide ES client is therefore the candidate for this proof, scoped in its
policy to exact managed executables. The standard client requires restricted
Endpoint Security entitlement authorization, root privilege, and Full Disk Access.
None of the installed provisioning profiles contains
`com.apple.developer.endpoint-security.client`. This does not establish whether
the capability has already been granted to the developer account.

No ES client has been deployed, no Full Disk Access was requested, and no
entitlement request was submitted. A draft is in
[endpoint-security-request-draft.md](endpoint-security-request-draft.md).

## What an entitled prototype must prove

Before enabling any update/removal operation:

1. Establish the execution barrier before checking for existing executions.
   Identify generation files by verified file identity, including direct paths,
   symlinks and alternate references; pathname spelling alone is insufficient.
2. Account for execs authorized before the barrier but not yet visible to a scan.
   A queue drain, delay, or quiet period is not automatically a kernel barrier.
3. Refuse while any relevant existing execution remains. Do not kill or suspend
   the user's running tools to force an update through.
4. Show that event loss, cache hits, deadlines, client/installer crashes,
   disconnects, and restart cannot permit a late exec during publication.
   Fail-closed deadline mode alone says nothing about a dead client.
5. Tie the barrier's lifetime to the exact installer operation. Keep immutable old
   generations on failure; do not erase files based on an inferred quiet period.
6. Exercise concurrent direct exec, an already-running tool, forks, failed exec,
   hard-link identity, a killed guard, and interrupted publication on signed builds.

Endpoint Security is a candidate, not yet a demonstrated solution. Requesting its
entitlement must not be represented as completing the proof. Update discovery and
policy UI can be developed independently, but actual publication remains disabled
until the invariant is established.

## Primary references

- [XNU execution permission checks](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/kern/kern_exec.c)
- [XNU file leases and entitlement checks](https://github.com/apple-oss-distributions/xnu/blob/main/bsd/vfs/vfs_subr.c)
- [Endpoint Security deadline modes](https://developer.apple.com/documentation/endpointsecurity/es_deadline_miss_mode_t)
- [Apple DTS on entitlement profiles for ES daemons](https://developer.apple.com/forums/thread/791996)
- Installed SDK: `usr/include/EndpointSecurity/ESClient.h`, descriptions of
  `es_new_client`, `es_new_descendants_client`, and `es_set_deadline_miss_mode`.
