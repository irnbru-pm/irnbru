# Homebrew generation upgrades

Homebrew layout and runtime-pinning requirements are superseded by
[ADR 0055](../../adr/0055-versioned-homebrew-kegs.md). Credential-integrated distributions
retain their existing generation rules.


Homebrew upgrades are explicit operations through `bru upgrade FORMULA...` or
Packages. Metadata checks remain read-only. An upgrade resolves and prepares a
fresh complete dependency closure in the existing isolated worker; it never
trusts a UI-supplied version, manifest or update-check result as authority.

The daemon verifies each affected active generation against its protected receipt.
It accepts replacement only of that generation's exact public links. New paths
must be absent. Missing, redirected, unmanaged and conflicting paths fail before
commit. Initial installation retains its no-replacement behavior.

Review includes the old and proposed versions and generation identities, all
proposed public paths, and links retired by the upgrade. All changed dependencies
are included. Explicit approval is required, including major, same-version
rebuilds or differently ordered versions; no automatic Homebrew upgrade policy
is introduced. Existing Isotope update policies are unchanged.

The one-use approval binds the operation, prepared manifests, dependency closure,
job, requester connection and expected public-link state. Publication rechecks
state, connection, and every sealed generation. Running-tool inspection defers
replacement of affected packages on a positive or indeterminate result. It is
advisory: a process can launch after inspection.

Before switching any link, the daemon durably records the exact old receipts and
new plan. Recovery accepts only the recorded old or new targets and rolls forward;
it cannot approve another candidate. Each link is renamed atomically, but the
whole public namespace is not one atomic transaction. This is safe only because
executables load their generation-pinned dependencies, not active `opt` links.
Retired public links are unlinked; all package payloads and old dependency
generations remain. Removal and garbage collection are still disabled.

Legacy full-bottle-v1 activation is not upgraded implicitly. It requires explicit
migration. Unsupported hooks, services and runtime-derived path exceptions remain
outside this increment. No package installation or upgrade grants Secret Use.

## Packages actions (November 13, 2026)

Right-clicking a package targets that row. Its context menu offers Uninstall and,
only for a known available update, Upgrade. Unknown, failed, current or newer
Homebrew results do not qualify as outdated. The toolbar Upgrade action processes
all known available updates independent of selection, including gh/AWS reviewed
catalog changes. Each operation uses the existing helper path and approval rules;
UI discovery results grant no new publication authority. Requests run sequentially,
stop on cancellation/failure, preserve completed upgrades, and refresh discovery
when finished. This is not an atomic multi-package transaction or automatic updates.
