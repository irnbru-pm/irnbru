# Parallel preparation, serialized activation

Adapt pkgx's unordered installation futures and aggregate progress display, with
one shared bottle downloader limiting active HTTP transfers to 50. Release each
slot when the response body ends; extraction and relocation hold no download slot.
Package preparation has no separate concurrency cap. Like pkgx, feed HTTP
chunks directly through decompression into tar extraction, with bounded backpressure.
No compressed tarballs are written or reused. Hash the full response while extracting
into a unique staging directory; verify the checksum before relocation. Retries use
fresh staging directories and join the failed extractor before starting again. No
background job may publish a keg, execute hooks, or change package state.

Feed prepared packages into activation in dependency order using the existing
journal, without waiting for all downloads. Run activation on a blocking worker
so hooks cannot stall downloads. Drain remaining preparation on failure; earlier
successful package commits remain installed.
Homebrew core hooks may edit shared `etc`, so those operations remain serialized.

Retain the persistent prefix-wide flock across the operation. Separate bru processes
wait, then reread installed state; the installer and service operations participate
in the same lock. Never unlink the lock inode. Locks are close-on-exec and are
released by the kernel if their holder exits. Per-package lock granularity would
require a separate redesign of shared state, shared hook outputs, and service holds.

One display spans state/lock checks, approval, resolution, download, and activation.
Preflight and installation use a spinner; transfers use pkgx's compact bar as soon
as sizes arrive. The total covers announced transfers, growing as queued downloads
start; an active transfer of unknown length uses a spinner. Terminal completion
clears the display without leaving per-package success lines. Notices suspend the
renderer so they cannot overwrite its frame.

Progress goes to stderr and uses ordinary lines on redirected/dumb terminals.
Capture terminal presentation capability before sanitizing the environment; never
restore caller environment variables to privileged subprocesses for presentation.

See the [pkgx review](../reviews/pkgx-installation.md) for source findings and tests.
