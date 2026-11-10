# Implementation status

The default workspace package is `bru`. It reuses zerobrew's core metadata,
dependency resolution, checksummed downloads, extraction, relocation, and
declarative hook interpreter. It uses a separate transaction manager because
the inherited installer activates packages before running hooks.

Implemented commands: install (including --reinstall), upgrade, uninstall, list, outdated,
plan, exec, and services list/cleanup/start/stop/restart/run/upgrade. Every install resolves fresh metadata;
download cleanup is automatic. Commands and service actions accept unambiguous prefixes instead of aliases. Daily
version checks advise rerunning the local installer.

Native installation resolves exact core formulae, then executable providers, then
substring/typo suggestions. Ambiguous providers and search suggestions require
an explicit terminal selection; no packages are installed until all names resolve.
`brew` as the executable name or `bru --brew` selects a compatibility subset:
exact formula lookup, `--formula`, qualified core names, and dependency-inclusive
`list`. Unsupported flags fail before privileged work. No tap support is added.

The runtime validates administrator membership and its installed identity,
clears inherited environment variables and extra descriptors for privileged work, serializes
mutations with a persistent prefix flock, and confines hook workers. Downloads allow up to 50 active transfers. Extraction and relocation run in
private staging directories without a separate package-preparation limit. Hooks and activation remain ordered; separate bru processes
serialize against the same lock. Progress is shown on stderr. User-service workers drop
to the invoking user's real and effective identity. Package activation journals
link/state changes; the next mutating invocation recovers an interrupted
transaction. Exec restores the captured environment only for the final command,
after dropping to the invoking user. Relocation and code-signing failures abort activation.

Tests cover sandbox write boundaries, symlink/hardlink escapes, denied network
access, chmod restrictions, transaction recovery, link conflicts, and actual
hook-worker failure preserving an old installation. The opt-in network test
downloads official jq/oniguruma bottles, relocates them, runs jq, checks dependency
protection, and uninstalls jq in a temporary prefix. A separate Node smoke test installs its
full dependency closure without public links, runs node, npm, and npx in a
package environment, then checks promotion into the shared prefix. The offline CA regression
exercises the real known hook, checks bundle permissions, and confirms that the
original shared-prefix write remains denied without official-core authorization.
Official-core workers additionally permit shared `etc` edits; regression tests
exercise that exception through both the sandbox and the installation worker.

The local installer passes its prerequisite and shell-syntax checks. Release
artifacts must link only system libraries; xz is bundled to avoid a dependency
on a user-writable Homebrew installation.

## Compatibility and validation limits

- Matching AV protocol-1 support is implemented in the sibling AV repository.
  It verifies Developer ID signatures, root-enrolled package identities, and live
  XPC peers, and requires fresh Approval.
  Both updated components must be installed; later bru updates need no AV restart.
  End-to-end approval through a privileged installation remains unverified.
- Dedicated-account transitions and actual LaunchAgent startup have not yet been
  exercised through a privileged local installation. Tests use temporary prefixes
  and the current account. No service account or system PATH file was created
  during development verification.
- Official core hooks may write shared `etc`. Other shared-prefix writes and
  mode-changing hooks remain blocked. Shared `etc` edits can survive hook failure.
  Third-party formulae remain unsupported and get no shared-write exception.
  ca-certificates, OpenSSL 3/4, and Node's npm assets now use reviewed keg-local
  outputs and manager-published links. User
  service adaptations are experimental, not a claim that every core service runs.
- Complex cron schedules currently require adaptations. TCP, UDP, and user-local
  Unix socket definitions translate into launchd sockets.
- Upgrade/outdated compare Homebrew package versions, formula revisions, and
  version schemes. Bottle-only rebuilds do not trigger upgrades or prevent reuse
  of installed dependencies. Older installed dependencies require an explicit upgrade.
  Explicit reinstall replaces even an identical bottle, preserves install intent and
  visibility, and restores the old keg/links/receipt on failure or interruption.
  Managed service holds still apply. Successful dependency updates and shared `etc`
  hook writes are not rolled back if the requested package reinstall fails.
- Old kegs remain after upgrades. Cleanup currently removes only unreferenced
  cached downloads. Activation is recoverable, not one atomic swap of every
  command and library symlink.
- Service launch reports launchd registration, not application health. Upgrade
  failure does not reverse successful dependency changes or database migrations.

See [local installation](local-install.md), [accepted decisions](adr), and
[upstream attribution](../UPSTREAM.md).
