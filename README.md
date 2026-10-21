# Automic Vault

av5 brings app-style identity and permissions to the command line, focused on
Max's own workflow: a lean core, useful approvals, and a tool-centric experience.
A very limited package catalog supplies signed tools. npm installation
protections are for v6.

[ADR 0009](docs/adr/0009-av5-launch-scope.md) defines the current launch scope and
supersedes the earlier Node/npm-first plan.

## av5 launch

- Prune Varlock integration, Secret Proxies, and Homebrew hardening. Varlock
  support belongs on Varlock's side.
- Rewrite the core engine so it is fast, lean, and well written, with explicit
  security boundaries and focused validation.
- Improve approval windows with useful request information and logos for major
  vendors. Logos help recognition; verification establishes identity.
- Supply vendor-code-signed binaries through a very limited catalog, preserving
  their signatures. Supply Automic Vault-signed Isotopes where suitable
  vendor-signed tools are unavailable. Keep upstream patches minimal.
- Organize the UI around tools rather than scattering related controls.
- Support explicit enrollment of an exact SHA-256 for unsigned tools such as
  herdr. Deprecate Launcher Bundles. Clearly explain the absence of runtime
  hardening and the resulting exposure of credentials and granted authority.
- Provide sensible defaults for common tools. Make detached-process access a
  per-Launcher setting, enabled by default for herdr.

Hash matching is evidence of enrolled file contents, not runtime hardening or
publisher identity. It deliberately changes the existing Launcher eligibility
model; its canonical definitions and live-execution checks must be designed
before implementation. Direct secret injection is less central to this release,
not yet removed.

An unsigned tool's changed SHA-256 requires explicit Approval to enroll the new
hash. Automated discovery may suggest candidates; it cannot silently extend trust.
Enrollment records the filepath and hash together: updating one installation
preserves separately enrolled versions at other paths.

SHA-based enrollment is limited to single-binary products. Multi-file products
such as AWS CLI are ineligible; hashing an entry point does not identify their
other executable contents. This limitation does not provide runtime hardening.

## Still open

Possibly use existing maintenance automations to discover release hashes for
important tools, including Homebrew-installed tools such as herdr. Discovery and
permission to trust a new hash are separate decisions. Automation changes remain
open; new-hash enrollment requires explicit Approval.

Possibly remove History. Removing the History UI and removing the current
record-before-release invariant are separate choices, both still open.

The small catalog's exact membership and the core rewrite's incremental delivery
plan remain to be settled. Managed Isotope updates retain the agreed separate
opt-in; treatment of major upstream upgrades remains undecided.

## Deferred

npm installation protections move to v6, including local/global installation
policy, protected npm/npx cache installations, resolved-plan authorization, and
package installation-script write confinement. Earlier ADRs preserve those ideas
as deferred proposals. General package execution approval and machine-wide
execution control remain outside the av5 launch.

## Shared model

The existing [domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md),
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md)
are authoritative for shared terms and security boundaries. Deliberate av5
changes to those boundaries must be reconciled there before implementation.
The scope decisions here do not change the shipped application's protections.

[Minimal Isotope patches](docs/adr/0005-minimal-isotope-patches.md) and
[authorization without runtime containment](docs/adr/0002-execution-approval-limits.md)
remain design constraints. Protect av5-owned installations and keep installation
authority separate from credential authority, without expanding the catalog or
reintroducing deferred npm protections.
