# pkgx installation review

Reviewed pkgx commit [`1a9512aa4675e3388ee1854aba5348926e2e9d95`](https://github.com/pkgxdev/pkgx/tree/1a9512aa4675e3388ee1854aba5348926e2e9d95).
Scope: `install.rs`, `install_multi.rs`, and the CLI spinner, plus their callers.
This is a focused source review, not a security audit of pkgx or its archive parser.
No changes were made to the upstream repository.

## Findings

1. **Interrupted publication is not repaired on retry.** The directory rename
   precedes version-link updates. An interruption or link error leaves the
   directory installed, and the next call returns at `dst_path.is_dir()` without
   repairing those links. Updating links also removes the old link before creating
   the replacement, leaving a visible gap. Use atomic link replacement and an
   idempotent repair/commit step for an existing directory.
   [Early return](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install.rs#L69),
   [publication](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install.rs#L115),
   [link replacement](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install.rs#L216).

2. **Minor-version links use a major-compatible range.** For a nonzero major,
   `Range::caret("1.2")` admits `1.9.0`. Installing `1.2.3` when `1.9.0` exists
   therefore returns before creating/updating `v1.2`. The range should be bounded
   to the same major and minor. Confirmed using the pinned `libsemverator 0.10.1`:
   `Range::caret("1.2").satisfies(&Semver::parse("1.9.0"))` returns true.
   [Selection and early return](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install.rs#L155).

3. **Batch concurrency is unbounded.** Collecting all install futures into
   `FuturesUnordered` starts the whole batch. Every install creates its own HTTP
   client and can open downloads, decompression work, and a blocking lock waiter.
   Large closures can exhaust resources. Bound whole-package preparation, not
   just one stage of it. Waiting for all results before returning an error is a
   useful property: it avoids ordinary error returns abandoning running installs.
   [Batch](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install_multi.rs#L21).

4. **A valid response without Content-Length is rejected.** The length is used
   for presentation, but its absence aborts installation. Unknown-length bodies
   should use indeterminate progress until completion.
   [Required header](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/lib/src/install.rs#L83).

5. **The displayed total includes a fictitious megabyte.** Initializing the
   length to 1,000,000 and adding actual lengths leaves the denominator too large;
   completed downloads cannot reach 100% through byte events. Late-discovered
   sizes can still move the percentage backwards. The `unsafe Send/Sync` impls
   are also unnecessary: `ProgressBar` already provides those auto-traits. They
   are not an identified soundness bug today, but bypass future compiler checks.
   [Spinner](https://github.com/pkgxdev/pkgx/blob/1a9512aa4675e3388ee1854aba5348926e2e9d95/crates/cli/src/spinner.rs#L67).

## Locking and integrity observations

The Unix directory flock spans the existence recheck, extraction, rename, and
link updates. Holding the original descriptor while a clone acquires the lock
is valid. Errors drop the descriptor and release the lock; no stale PID lock
needs removal. The lock-acquisition `expect` should return an error instead of
panicking. Directory locks require cooperating cleanup tools to retain the locked
inode; deleting/recreating it can split the lock domain.

This install path streams the HTTPS response directly into decompression and
extraction without comparing an expected artifact digest or signature. That is
an integrity limitation, not evidence of an exploited vulnerability. It was not
copied into bru: bru retains its existing checksum-verified bottle downloader and
extraction checks. Tar-parser adversarial testing and the broader update trust
chain were outside this review.

## Adaptation in bru

- Reuse pkgx's aggregate spinner/bar presentation and unordered-future batch
  pattern, with Apache attribution and `LICENSE-PKGX`.
- Four concurrent jobs share one downloader and perform download, checksum
  verification, extraction, and relocation in private staging directories.
- A failed preparation batch activates nothing. All started jobs finish before
  an ordinary error return; temporary directories are removed by their owners.
  Cancelling a future can leave blocking work finishing in its private directory,
  but that work cannot publish a keg, run hooks, or change installed state.
- Hooks and activation run in dependency order after preparation. This avoids
  racing core hooks in shared `etc`. Existing transactional link recovery remains.
- A persistent prefix-wide `flock` serializes separate bru processes, including
  cleanup, services, and the installer. State is read after acquiring it. The
  file is never unlinked; it is opened without following symlinks and with
  close-on-exec. **Separate bru processes remain serialized**, rather than adopting
  pkgx's per-project lock granularity, because bru shares prefix links and state.
- Progress is stderr-only, uses real discovered totals, resets retry byte counts,
  handles unknown-size downloads, and clears on scope exit. Redirected or
  dumb terminals receive plain lines. Terminal capability is captured before
  bru clears its privileged environment, including stderr color and NO_COLOR policy.
  The same display starts before preflights, shows pkgx's compact transfer bar,
  then returns to a spinner for activation. Queued transfers no longer hide the
  bar until the last package starts; totals grow as sizes arrive. Terminal success
  clears the line instead of leaving package-by-package completion chatter.

## Verification

Tests cover cross-process flock exclusion and release after SIGKILL, lock-file
symlink rejection, simultaneous installers reusing completed packages, dependency
activation before a dependent hook, failed preparation publishing nothing and
cleaning staging directories, progress accounting with retries/unknown sizes,
and existing hook-failure/journal recovery behavior. PTY tests cover status before
catalog validation, 40/80/120-column rendering, colors after environment sanitization
with stdout redirected, NO_COLOR, and clearing before command output. Real jq and Node dependency
closures exercise relocation from temporary staging paths and exec-only packages.
The tests use temporary prefixes; the installed privileged binary was not replaced.

The bru path now also adopts pkgx's streaming extraction: HTTP chunks feed the tar
extractor through a bounded channel while SHA-256 is computed. No bottle cache is
read or written. A verified temporary directory proceeds to relocation and activation;
failed attempts are joined and discarded. The upstream zerobrew CLI retains its
separate cached downloader. Tests prove extraction begins before the response ends,
including responses without Content-Length, and checksum failures leave no staging
files. `bru cleanup` removes legacy tarballs even for installed packages.
