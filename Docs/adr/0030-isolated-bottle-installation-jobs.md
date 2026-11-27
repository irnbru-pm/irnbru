# Isolated bottle installation jobs

ADR 0038 adds narrowly reviewed Node dependency preparations and documents the
CLI/helper/worker/publication divide. Its fixed OS certificate-export utility
is an additional worker executable; arbitrary package hooks remain prohibited.

The root installer owns preparation jobs. The CLI supplies formula names, never
paths, manifests, worker commands, or artifact URLs. A dedicated, non-login
preparation account has no installation or credential authority. The installer
copies and verifies its bundled signed worker into protected storage before
launching it with cleared groups/environment, resource limits and a private job
directory. The worker enters a mandatory sandbox before resolution or extraction:
writes are confined to the job; package programs and hooks cannot execute.

After the worker exits, the installer independently validates the complete plan,
exact dependency closure, manifests and proposed public links. It retains that
plan server-side. The helper displays the concrete package versions, sources,
digests and destinations, then applies this Mac's existing authentication rule.
Approval binds a one-use job ID and plan digest to the same authenticated helper
connection and expected installation state. Disconnect, cancellation,
changed settings or changed state invalidate uncommitted authority. Preparation
is not installation approval and grants no Secret Use.

Only verified bytes are copied into protected generations. Initial activation
uses an approved, durable journal: crash recovery completes those same links,
never substitutes another candidate or overwrites unrelated paths. Existing
package generations and dependencies are retained. An installation becomes
committed when its approved activation journal is durably recorded; disconnect
after that point does not undo it.

Initial scope is supported gzip Homebrew core bottles, with complete resources
and exact dependency paths. Updates, removal, hooks, services and system etc/var
publication remain disabled. Hooks and unsupported mutations are rejected.
[ADR 0031](0031-supplied-configuration-and-data.md) permits supplied etc/var
payloads as protected files under our prefix, without system publication. gh remains the
reviewed Isotope route, never a Homebrew fallback. gh retains its existing publisher. ADR 0032 moves jq to the general bottle
pipeline; existing legacy command links require explicit maintenance.

## Limits and local prerequisites

Before starting a bottle worker, the privileged helper creates or validates `_irnbru_prepare`, a hidden, disabled-login
system identity with `/var/empty` as its home and no supplementary groups passed
to the worker. The worker accepts at most 32 resolved packages and 4 GiB of
prepared file data per job, with the streaming per-bottle bounds from ADR 0029.
The supervisor bounds wall time (10 minutes), output (1 MiB), CPU time (300
seconds), sampled physical footprint (1 GiB), individual file size (384 MiB), file descriptors
(256) and processes for the preparation UID (32). Package approval has no elapsed-time deadline while awaiting the user. It cannot
be transferred to a fresh connection or reused. Disconnect and cancellation
still discard the pending request; changed installation state still rejects
publication. The worker's time and resource limits apply to preparation, not to
the user's review.

November 11, 2026: removed the original five-minute review/approval expiry.
Human response time does not determine validity: the exact prepared plan stays
bound to its live authenticated connection, and publication revalidates the
installed state and prepared contents. A pending review retains its bounded job
and occupies the existing single-review slot until resolved or disconnected.

A root-owned lock is inherited by the worker and marked close-on-exec before
relocation. The worker monitors its daemon parent. A new daemon cannot start a
second worker while an old worker retains that lock; after acquisition it can
remove abandoned root-owned UUID job directories. Completed preparation becomes
inaccessible to the preparation UID while its review is pending.

Apple Command Line Tools are currently required. The installer checks root-owned,
non-writable ancestors and verifies the Apple signatures of `install_name_tool`
and its `libcodedirectory` dependency. Relocation uses that exact toolchain path,
not the `/usr/bin` dispatcher or a caller-selected developer installation. Only
that tool and `/usr/bin/codesign` may be executed by the sandbox. TLS/DNS and
necessary system trust/name-service access are allowed; user homes and arbitrary
filesystem writes/executables are not. No hook exception is inherited from the
standalone bru worker.

System DNS also requires outbound access to the exact Unix socket
`/private/var/run/mDNSResponder`; allowing only UDP port 53 does not support
macOS name resolution. The profile probe's `--network` option covers this path.

The initial public-link limit is 4,096 paths per plan. Existing matching generation
links may be reused; every differing file/link remains a conflict. Receipts live
inside their protected generations. The short-lived approved activation journal
is adjacent to publication in `/opt/bru/.bottle-activation.json`; worker jobs live
under `/private/var/lib/irnbru/jobs`. No caller controls these paths.

Validation commands: `swift test --filter AV5InstallationTests`, Rust bru tests
with `--features integrated`, `Scripts/test-preparation-isolation.sh`, then a
signed local `bru install zstd` including deny/disconnect and allow checks.
The isolation probe is a developer test executable, never bundled in the app.

The unprivileged `python3 Scripts/test-preparation-profile.py` check also exercises
the exact profile: allowed job writes and ad-hoc signing, denied external sentinel
reads/writes, and denied arbitrary execution. On macOS 27, dyld requires read
access to the root directory itself to initialize libignition. This is an exact
`literal "/"` allowance, not recursive filesystem read access.

macOS rejects finite `RLIMIT_DATA`/`RLIMIT_AS` values on this host. The daemon
therefore samples worker footprint every 100 ms and terminates the job on excess
or inspection failure. This is a monitored budget, not a strict kernel memory
ceiling; transient allocation can exceed it between samples. Archive and file
limits independently constrain the supported preparation pipeline.

## Local verification (2026-11-10)

The signed app and root installer on macOS 27 prepared and installed zstd
1.5.7_1 with lz4 1.11.1 and xz 5.8.4 using the dedicated preparation identity.
Canceling before publication installed no command links. Disconnecting during
review now closes the dialog and its installer connection; a fresh request gets
a new review digest. Approving a subsequent request also verified reuse of the
same protected generations. The modal review explicitly monitors its requester
and deadline because a cooperative Task monitor cannot run reliably inside that
modal loop.

Compression/decompression round-tripped; dylib references use retained dependency
generations and generation-local loader paths. All 193 installed paths were
root-owned, with no ACLs or ordinary-user write access to files/directories;
write-open probes against the command, library and documentation failed.
The job directory was empty after completion. Existing jq and gh commands still
ran, with gh reporting the Automic Vault Isotope build.

The 52 Swift installation tests and 43 Rust bru library tests pass. Separate
sandbox probes verified allowed job writes/signing/network access and denied
unrelated reads/writes/execution. This validates the supported initial-install
path, not the entire Homebrew catalog, system etc/var publication, or updates.
