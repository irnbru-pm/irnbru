# Use /opt/irnbru and one reviewed installation interface

Historical reset behavior below is superseded: the current development reset
targets `/opt/bru` (ADR 0026) and preserves it as a backup rather than deleting it.
See `docs/development.md` for the current reset/recreation procedure.

Accepted November 10, 2026. The user requested a fresh `/opt/irnbru` installation
and a script they will run to remove the current development installation.

## Prefix and isolation

Move AV5-managed package generations and commands to `/opt/irnbru`. This applies
to gh, jq, the AWS vendor tree and its launcher, running-tool checks, and live
Target validation. No compatibility symlink or automatic adoption of old
receipts is provided. Existing `/opt/av/av5` binaries do not establish managed
Target identity in the new helper. Reinstall from the new signed catalog.

Use a distinct root Mach service and LaunchDaemon registration,
`com.automicvault.av5.irnbru-installer`. Otherwise an older daemon could answer
with an identical gh artifact digest while still operating on the old prefix.
The new helper must not connect to that endpoint. Keep code-signing identity,
app/helper bundle IDs, credential Keychain groups, policies and existing gates
unchanged. Service separation is a publication-boundary change, not a product
branding change or authority migration.

`reset-irnbru-prefix.sh` defaults to an explanatory dry run. Explicit `--apply`
requires sudo, stopped app/helper processes, root-owned non-symlink paths, no
mounted subtree and no open files under the selected prefixes. Stop either
installer service before checking open files, since the daemon retains a prefix
descriptor. It deletes only `/opt/irnbru` and `/opt/av/av5`, then creates a fresh
root-owned `/opt/irnbru`. It does not touch `/opt/bru`, the rest of `/opt/av`,
Keychain values, policies, or AV4.

This is operator-controlled destructive development maintenance. The user must
stop tools and avoid new launches throughout it; a process/open-file scan cannot
close the direct-launch race. It is not an implementation of ordinary package
removal or garbage collection, which remain disabled. No automatic reset or
production migration runs during app startup.

## Shared installation path

`ManagedPackage` binds the supported stable package identities to their reviewed
source and candidate. gh always selects the existing Isotope; jq selects its
reviewed Homebrew closure. Unknown names and mismatched candidates fail before
publication. Both use one installation review UI and authenticated management
interface, with per-Mac authentication, connection/revision checks and fixed
source-specific publishers. Legacy management methods delegate to this path;
they do not bypass it or create another manager.

Keep gh's signature/runtime checks, receipt format, credential handling and update
policy. Initial installation grants no credential authority. The underlying
single-file and multi-file publication implementations remain appropriate to their
artifacts; a common interface does not require weakening either format.

The new prefix and shared flow require signed live validation after the user runs
the reset. CLI package-command work and broader source/update unification are not
implied by this increment. Do not report the entire stage-three milestone complete
until its remaining delivery and credential checks have been demonstrated.
