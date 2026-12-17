# Reviewed cleanup of inactive package versions

Accepted December 17, 2026. [Issue #34](https://github.com/irnbru-pm/irnbru/issues/34)

Upgrades keep previous versions by default. Run `bru cleanup` to review eligible
versions across installed Homebrew formulae, tap formulae and binary casks.
Passing package names limits the review to those packages. Managed launchers,
language package stores, caches and packages without an active version stay
outside this operation.

The installer derives the selection from protected receipts and active links.
It keeps the current version and every version of any dependency named by an
active receipt or a retained Homebrew receipt. An old consumer can still run,
and [versioned kegs](0055-versioned-homebrew-kegs.md) can record a dependency
without its exact version. Removing an old consumer can make more space
available on a later run. Public exports and relocation aliases that point
directly into a generation also protect it.

The same executable-path check used for upgrades skips running generations.
This is advisory. It cannot see every interpreter, mapped library, external
reference or inaccessible process, or prevent a concurrent launch. Stop
programs and services using old versions before approving cleanup.

The one-time approval binds the connection, job, selection, active directories,
receipt hashes and filesystem identities. Under the installer lock, recompute
the selection and verify all listed files against their receipts, rejecting
extra files. Check the connection, active link, directory identity and running
executables again for each deletion. Preserve installation intent, settings
and public links.

Each directory commits separately by exclusive rename into a protected staging
location. Before the rename, persist a journal identifying the directory.
Recovery only finishes deleting a detached directory with the recorded device
and inode. It never retries the rename or removes a replacement at the original
path. An interruption can leave an approved batch partially complete. Run
cleanup again to review what remains.
