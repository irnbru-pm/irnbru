# First Rust CLI reconciliation increment

Verified locally November 10, 2026. Decision and remaining sequence:
[ADR 0028](../ADRs/0028-rust-bru-reconciliation-and-filesystem-layout.md).

- The app embeds the vendored Rust bru binary with its integrated feature;
  the temporary Swift package CLI and SwiftPM executable target are removed.
- Signed build passed strict deep verification. The CLI retains the existing
  package-client signing identifier and no setuid privileges.
- 40 Rust bru library tests passed, including gh overrides for direct/dependency
  resolution, canonical aliases and rejection of metadata-supplied source claims.
- 44 relocation tests passed with system-config enabled, including native-keg
  relocation/signing/execution and new text, binary-offset and component-boundary
  checks for etc/var. Four existing pinned planner tests passed without that feature.
- All 92 Swift tests passed.
- The signed Rust executable resolved zstd/lz4/xz via core and gh via the Isotope
  route, listed the actual protected jq/gh installations through authenticated
  IPC, and rejected mixed unsupported install requests before mutation.
- The existing IPC probe verified unsigned/wrong-role rejection, stale-candidate
  rejection, and denial of management methods through either service/interface.
- Brew-compatible gh installation reached the same helper and correctly refused
  an already-installed package. No packages were removed to test fresh approval.

The tested app is staged; replacing the registered Applications bundle and
refreshing `/opt/bru/bin/bru` require the usual administrator setup. Existing
package files, system configuration and runtime data were not migrated.

At the time of this November 10 validation (superseded by the current
[integration plan](../../Planning/irnbru-integration-plan.md)), not yet implemented: arbitrary bottle publication, isolated preparation account,
full pkg generations with pinned dependencies, system config/data publication,
upgrade/removal/service adaptation. The etc/var relocation feature is currently
library support, not authorization to write into those system directories.
