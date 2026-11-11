# irnbru (AV5 integration)

The next version brings irnbru's Homebrew-bottle package foundation into AV5:
protected installations, with execution control and secrets management added
for supported packages. One tool-centric application owns the experience.

This is the accepted direction, not completed integration. Start with `jq` from
Homebrew and the existing credential-aware `gh` Isotope. `jq` initially gets
protected installation; `gh` keeps its credential-use controls. Neither implies
machine-wide execution control or protection for every Homebrew package.

Follow the [incremental integration plan](docs/irnbru-integration-plan.md) and
[ADR 0022](docs/adr/0022-irnbru-package-manager.md). Existing implementation and
prior scope are recorded below; ADR 0022 supersedes their limited-catalog goal.
The app is `IrnBru.app` and packages currently install under `/opt/bru`. Signing
identities, Keychain groups and policy storage remain unchanged.
[ADR 0028](docs/adr/0028-rust-bru-reconciliation-and-filesystem-layout.md) defines
the target store layout and system `/etc` and `/var` relocation. Supplied files
stay under `/opt/bru/etc` and `/opt/bru/var` for manual copying; see
[ADR 0031](docs/adr/0031-supplied-configuration-and-data.md).

Requires Apple Silicon and macOS 27 or later. Automic Vault 4.x remains supported
for users of earlier macOS versions. Complete the single-Mac product before
resuming remote approvals.

## Development

The first irnbru integration increment supplies a read-only package planner:

```sh
cargo run --locked --manifest-path Tools/PackagePlan/Cargo.toml -- jq
```

The planner resolves candidates without installing packages or contacting the
credential helper. The app now also installs a reviewed `jq` runtime from its
sealed catalog: select jq in Tools, enable/update the installer if offered, then
choose Install. The installed command is `/opt/bru/bin/jq`; jq updates and
removal remain disabled. See [stage-two validation](docs/irnbru-stage-2-validation.md).


The AppKit app and menu helper communicate through authenticated management
IPC. Managed GitHub CLI and AWS CLI installations use protected generations,
with credential-use approvals in the menu helper. Updates retain old generations;
removal and cleanup remain disabled. Build and run alongside av4 using the
[development instructions](docs/development.md). See the
[stage-five validation notes](docs/stage-5-validation.md) for tested coverage and
remaining account checks.
Patched AV organization clones live in [Isotopes](Isotopes/README.md).

## Previous AV5 launch baseline

The following records the earlier scope. The integration plan above is the active
sequence; existing security invariants remain unless explicitly superseded.

- Prune Varlock integration, Secret Proxies, and Homebrew hardening. Varlock
  support belongs on Varlock's side.
- Rewrite the core engine so it is fast, lean, and well written, with explicit
  security boundaries and focused validation.
- Build the Mac management and approval windows directly with AppKit, without
  SwiftUI. Use the relevant Axiom skills during implementation.
- Present approvals as small, persistent notifications stacked at the top right,
  with an action to open full details in the main app. Avoid taking focus when
  requests arrive, and play no notification sounds. Include useful request information and logos for major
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
- Defer herdr and pi packaging beyond the MVP. Deprecate generic Launcher Bundle enrollment.
- Provide sensible defaults for common tools. Make detached-process access a
  per-Launcher setting.

SHA-based enrollment is dropped. Harness support comes through maintained packages
and suitable existing signed distributions. Each package must satisfy live
Launcher identity and runtime-protection checks; the app bundle format alone is
not sufficient. Packaging grants no credential authority by itself.

Direct secret injection is less central to this release, not yet removed.

The MVP catalog is GitHub CLI (`gh`) and AWS CLI (`aws`).
The initial implementation also includes the SSH Agent Gate and GPG Signing Gate,
preserving their current behavior.
Preserve current AV credential handling and authorization behavior for `gh` and
`aws`, adapting them to managed installation and the new engine.
GitHub CLI is the first complete implementation slice. Follow the
[incremental implementation plan](docs/implementation-plan.md). See
[the process and remote-approval decision](docs/adr/0010-helper-owned-engine-and-mac-approvals.md).

## Still open

Helper communication interfaces remain to be settled. Remote approval recovery
uses account-wide key rotation and re-enrollment; individual-device revocation
is deferred. Mac enrollment uses the existing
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
authority separate from credential authority, while expanding the catalog through ADR 0022 without reintroducing deferred npm
protections.

Install the signed command-line client and configure new login shells:

```sh
./scripts/install-cli.sh  # asks for sudo for setup only
/opt/bru/bin/bru status
/opt/bru/bin/bru install jq
```

Requires `/Applications/IrnBru.app` and its enabled installer. Package installation
is reviewed in the app. The CLI is the integrated Rust bru crate: `bru plan FORMULA...`
resolves ordinary core packages, with gh selected as an Isotope. Publication still
supports jq and gh while the general protected backend is being integrated.
