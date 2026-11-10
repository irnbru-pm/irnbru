# Publish the reviewed jq bottle closure as one generation

Update: [ADR 0025](0025-irnbru-prefix-and-shared-installation.md) moves the
managed prefix to `/opt/irnbru` with explicit user-run reset and a distinct
installer service. Paths below record the original implementation.

November 10, 2026. Implements the first bounded bottle publication under ADR 0023.

Preparation is a developer/build-time operation, not privileged installation.
A pinned jq/oniguruma plan must exactly match the resolved official-core metadata.
The irnbru downloader verifies both bottle digests while extracting into private
unprivileged temporary directories. Reject installation hooks. Copy only the
reviewed jq executable, libjq, libonig, license notices, manual and provenance.
Relocate library references to generation-local `@loader_path` paths, reject
unexpected non-system dependencies and rpaths, and ad-hoc re-sign changed Mach-O
files. No publisher identity or credential eligibility is claimed for these
Homebrew-derived executables. Preparation verifies execution before sealing them.

The signed application contains that prepared runtime and a complete manifest.
The publisher compiles in the manifest digest, version and size. This is a small
reviewed catalog, not authorization to fetch or publish arbitrary network plans.
The upstream bottle digest identifies downloaded bytes; the manifest digest
identifies the transformed runtime including provenance. Both are retained.

The app reviews jq and its dependency as one initial installation. Cancel sends
no mutation request. Confirm sends the exact candidate through authenticated
management IPC. The helper checks installer candidate/state, applies the existing
per-Mac authentication setting, rechecks policy revision and requester connection,
and dispatches the same candidate. The publisher rejects a different candidate
or any existing jq command, including one created during concurrent publication.
The signed app's explicit Install action is the human approval surface; no CLI
installation request or persistent installation-policy shortcut exists yet.

Root publication uses the existing descriptor-relative traversal, bounded reads,
private staging, independent file hashing, fixed ownership/modes and process-wide
lock. It neither extracts archives nor executes package code. It publishes the
whole closure under `/opt/av/av5/bottles/<manifest-digest>` then creates the managed
`bin/jq` symlink without overwriting a conflicting command. Invalid input never
activates a partial generation. Incomplete private staging may remain after
failure; complete published generations are never deleted, and a retry verifies
an existing candidate before activation.

jq has no credential integration or Execution Gate. Installation does not grant
Secret access. Updates, removal, cleanup and shared dependency activation remain
disabled. Treat the dependency closure as a single generation for this first
package; a future common package lifecycle may reuse dependency generations only
when it preserves exact runtime references. Existing gh/AWS receipts and gates
remain unchanged.
