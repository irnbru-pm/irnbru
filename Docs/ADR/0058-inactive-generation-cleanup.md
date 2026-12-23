# Reviewed cleanup of inactive package versions

Accepted December 17, 2026. [Issue #34](https://github.com/irnbru-pm/irnbru/issues/34)

Upgrades keep previous versions by default. Run `bru cleanup` to review eligible
versions across installed Homebrew formulae, tap formulae, binary casks and AWS CLI.
Passing package names limits the review to those packages. Other managed launchers,
language package stores, caches and packages without an active version stay
outside this operation.

[Issue #58](https://github.com/irnbru-pm/irnbru/issues/58) extends cleanup to
`awscli`. A launcher refresh stages a complete revision using verified local
vendor files. It clones each manifest file on supported volumes and copies
the bytes otherwise. The active pointer is `bin/aws`. Cleanup checks the
effective AWS receipt, including any earlier launcher sidecar, and the
vendor manifest. A directory suffix identifies a local installation revision.
The receipt supplies the upstream version.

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

## AWS launcher verification (#58)

Two disposable Tart guests ran signed development builds without AWS credentials.
With the old launcher suspended, refresh activated `2.43.6_2` and left the
original tree unchanged. Both commands completed `--version`. Cleanup excluded
the running copy and rejected a reviewed plan when a vendor process started
before confirmation.

With a legacy launcher sidecar and `2.43.6_2` occupied, refresh selected
`2.43.6_3`. Restoring the original link simulated an interrupted switch.
Retry reused the staged launcher inode. After the old process exited, cleanup
removed both inactive copies and left the active command working.

In both guests the shared allocator test supplied a hypothetical upstream
`2.43.6_2` and got `2.43.6_2_2` when the local revision occupied its name.
The receipts distinguished the two versions. AWS manifest validation still
requires a three-component numeric version.
