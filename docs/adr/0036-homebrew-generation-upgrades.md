# Homebrew generation upgrades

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
