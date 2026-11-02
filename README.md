# Automic Vault

av5 brings app-style identity and permissions to the command line, focused on
Max's own workflow: a lean core, useful approvals, and a tool-centric experience.
A very limited package catalog supplies signed tools. npm installation
protections are for v6.

Requires Apple Silicon and macOS 27 or later. Automic Vault 4.x remains supported
for users of earlier macOS versions.

[ADR 0009](docs/adr/0009-av5-launch-scope.md) defines the current launch scope and
supersedes the earlier Node/npm-first plan.

## av5 launch

- Prune Varlock integration, Secret Proxies, and Homebrew hardening. Varlock
  support belongs on Varlock's side.
- Rewrite the core engine so it is fast, lean, and well written, with explicit
  security boundaries and focused validation.
- Build the Mac management and approval windows directly with AppKit, without
  SwiftUI. Use the relevant Axiom skills during implementation.
- Present approvals as small, persistent notifications stacked at the top right,
  with an action to open full details in the main app. Avoid taking focus when
  requests arrive. Include useful request information and logos for major
  vendors. Logos help recognition; verification establishes identity. Preserve
  “Allow for 10 minutes” and “Deny for 2 minutes.” Add an approval-dropdown action
  opening gate settings in a subordinate modal for the current Verified Launcher
  and Access Level, allowing a persistent rule to be configured during approval.
- Supply vendor-code-signed binaries through a very limited catalog, preserving
  their signatures. Supply Automic Vault-signed Isotopes where suitable
  vendor-signed tools are unavailable. Keep upstream patches minimal.
- Use one Tools view for installed and available catalog tools, with installed
  tools first. Do not separate installation into another catalog view.
  Selecting a tool opens one detail page for its installation status, credentials,
  and permissions, showing only sections relevant to that tool.
  Harness pages show access across tools; edits there and on tool pages update
  the same underlying gate rules.
  Distinguish inherited gate defaults from explicit Launcher-specific overrides.
- Remove persistent Authorization History and its UI/CLI surfaces, including the
  requirement to record before releasing a Secret. Keep authorization checks and
  enforcement state. See [ADR 0011](docs/adr/0011-remove-persistent-authorization-history.md).
- Ship a separate main app and menu bar helper. The helper owns most machinery;
  the outer main app launches it and displays its model through cross-process
  communication. The helper owns pending approvals and their compact notifications,
  while the main app presents full details. The helper continues working
  when the management window closes.
  Command-Q quits only the main app; “Quit Automic Vault” in the menu bar stops both.
  The helper starts at login without opening the main window, with a setting to
  disable automatic startup. Preserve the current app’s crash/recovery behavior.
- Support approvals from other Macs through the relay, with enforcement remaining
  on the Mac originating the operation. Include Blessing, reblessing, and other
  supported approval workflows on enrolled Macs and phones, so agent requests
  can be handled from any of those devices.
- Package supported harnesses ourselves when no suitable signed distribution
  exists. Package herdr as an app; use the existing pi app bundle after verifying
  its source and security properties. Deprecate generic Launcher Bundle enrollment.
- Provide sensible defaults for common tools. Make detached-process access a
  per-Launcher setting, enabled by default for herdr.

SHA-based enrollment is dropped. Harness support comes through maintained packages
and suitable existing signed distributions. Each package must satisfy live
Launcher identity and runtime-protection checks; the app bundle format alone is
not sufficient. Packaging grants no credential authority by itself.

Direct secret injection is less central to this release, not yet removed.

The launch catalog is herdr, pi, GitHub CLI (`gh`), and AWS CLI (`aws`).
Preserve current AV credential handling and authorization behavior for `gh` and
`aws`, adapting them to managed installation and the new engine.
Herdr is the first complete implementation slice: installation, launcher
recognition, approvals, and detached processes. See
[the process and remote-approval decision](docs/adr/0010-helper-owned-engine-and-mac-approvals.md).

## Still open

Identify and verify the intended pi bundle. Design and validate herdr's app
packaging, CLI entry point, and detached-process behavior.

Helper communication interfaces and remote Mac
revocation remain to be settled. Mac enrollment uses the existing
iCloud Keychain account key with an explicit opt-in on each Mac, authenticated
with biometrics or the Mac account password when biometrics are unavailable.
Approval windows retain a per-Mac setting to require Touch ID where available,
covering both local and remote requests presented on that Mac.
Remote requests appear on every other enrolled Mac; the first valid response
accepted by the originating Mac resolves the request and dismisses the others.

Managed Isotope automatic updates are a separate opt-in for minor and patch
releases. Major upgrades require explicit approval. Enabling requires biometrics,
with the Mac account password as fallback when biometrics are unavailable.
Disabling requires neither.
Settings provides an on/off default, with per-tool overrides. Tools without an
override follow that default, which starts off.
Both automatic and manual updates refuse to replace a tool while it is running.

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
