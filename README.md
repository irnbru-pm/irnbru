# IrnBru

IrnBru is a new kind of package manager for a new kind of developer.
It installs Homebrew packages but immutably—you still don’t need `sudo` but you
do have to approve installs with your fingerprint.
Packages that count get execution control so agents and malware can’t just do
whatever they want without a human in the loop.
Crucial packages are patched so they stop storing plaintext secrets.

Update, install, approve execution and control secrets for packages across all
your Macs or even from your iPhone.

> From the creator of Homebrew.

---

The integrated Rust `bru` installs supported Homebrew core bottles and selects
the credential-aware `gh` Isotope. `jq` gets protected installation; `gh` keeps
its credential-use controls. Neither implies
machine-wide execution control or protection for every Homebrew package.

Follow the [incremental integration plan](docs/irnbru-integration-plan.md) and
[ADR 0022](docs/adr/0022-irnbru-package-manager.md), which supersedes the earlier
limited-catalog goal.
The app is `IrnBru.app` and packages currently install under `/opt/bru`. Signing
identities, Keychain groups and policy storage remain unchanged.
[ADR 0028](docs/adr/0028-rust-bru-reconciliation-and-filesystem-layout.md) defines
the target store layout and system `/etc` and `/var` relocation. Supplied files
stay inside each keg as `etc.example` and `var.example` for manual copying; see
[ADR 0034](docs/adr/0034-keg-local-supplied-examples.md).

Requires Apple Silicon and macOS 27 or later. Automic Vault 4.x remains supported
for users of earlier macOS versions. Complete the single-Mac product before
resuming remote approvals.

## Development

The installed CLI uses the protected publisher:

```sh
bru plan jq
bru install jq
bru upgrade jq
bru list
```

Installation and upgrades prepare a fresh candidate and show its concrete review
in IrnBru. Packages lists installed versions and provides Refresh (including
update checks) and Upgrade. Discovery does not authorize publication; Homebrew
upgrades require review unless the package is already current. Previous payload and dependency generations are retained.
Removal, cleanup and services remain unavailable. See the
[current plan](docs/irnbru-integration-plan.md) for scope and validation status.

The AppKit app and menu helper communicate through authenticated management
IPC. Managed GitHub CLI and AWS CLI installations use protected generations,
with credential-use approvals in the menu helper. Updates retain old generations;
removal and cleanup remain disabled. Build and run alongside av4 using the
[development instructions](docs/development.md). See the
[stage-five validation notes](docs/stage-5-validation.md) for tested coverage and
remaining account checks.
Pinned IrnBru Isotope source lives in [Isotopes](Isotopes/README.md).

## Compatibility

See [package compatibility](docs/package-compatibility.md) for supported bottles,
runtime path exceptions, supplied configuration files, and recovery steps.
Installation protects the published files; credential and Execution Gate coverage
are separate, per-tool integrations.

The earlier AV5 scope and decisions remain in the
[historical implementation plan](docs/implementation-plan.md) and [ADRs](docs/adr/).
The [IrnBru integration plan](docs/irnbru-integration-plan.md) is the current backlog.

## Shared model

The existing [domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md),
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md)
are authoritative for shared terms and security boundaries. Deliberate IrnBru
changes to those boundaries must be reconciled there before implementation.
The scope decisions here do not change the shipped application's protections.

[Minimal Isotope patches](docs/adr/0005-minimal-isotope-patches.md) and
[authorization without runtime containment](docs/adr/0002-execution-approval-limits.md)
remain design constraints. Protect IrnBru-owned installations and keep installation
authority separate from credential authority while expanding the catalog without
reintroducing deferred npm protections.

Install the signed command-line client and configure new login shells:

```sh
./scripts/install-cli.sh  # asks for sudo for setup only
/opt/bru/bin/bru status
/opt/bru/bin/bru install jq
```

Requires `/Applications/IrnBru.app` and its enabled installer. Package installation
is reviewed in the app. The CLI is the integrated Rust bru crate: `bru plan FORMULA...`
resolves ordinary core packages, with gh selected as an Isotope. Compatible core
bottles use isolated preparation and approved publication.
