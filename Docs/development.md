# Development

Requires Apple Silicon, macOS 27+, Xcode with the macOS 27 SDK, and the AV Developer
ID signing identity. The app is AppKit-only; the authorization module uses the same GraphQL parser
as Automic Vault 4.
Use the relevant Axiom skills for macOS, concurrency, security, testing, and UI work.

```sh
./Isotopes/gh/prepare.py
swift test --scratch-path Build/swift-debug
./Scripts/build.sh --install --run
./Tests/Integration/test-ipc.sh
```

Use `--scratch-path Build/swift-debug` for manual SwiftPM builds and tests.
Without it, SwiftPM creates its default `.build/` directory.

The build produces a locally signed, not notarized, application. Signing defaults
to `Developer ID Application: Max Howell (ZU76A67LGU)`; `IRNBRU_SIGNING_IDENTITY` may
select another identity from that team. XPC deliberately does not accept ad-hoc
signing or arbitrary developer teams. The IPC test temporarily signs a probe as
the app role using that same private key, then removes it. Run it only with the
menu bar helper running. The probe tests management connectivity.

App builds compile reviewed release pins. The helper downloads each Isotope when a user installs or updates it. Run `Isotopes/gh/prepare.py` before the signed gh artifact test. [Isotope releases](../Isotopes/README.md)

Open the app and choose Enable Privileged Helper. macOS requires administrator approval
for its root LaunchDaemon. Approve it in System Settings, then Refresh and Install
GitHub CLI. Invoke it with `/opt/bru/bin/gh`.
The build script keeps an unchanged registered installer running. If privileged
inputs change, it requests administrator authentication before replacing it.

## Lifecycle and isolation

- Main app: `dev.mxcl.irnbru`; helper: `dev.mxcl.irnbru.helper`.
- Management service and launch-agent label: `dev.mxcl.irnbru.engine`.
- Transient bootstrap plist: `~/Library/Application Support/dev.mxcl.irnbru/LaunchAgent.plist`.
- Login plist: `~/Library/LaunchAgents/dev.mxcl.irnbru.engine.plist`.
- Startup preference: helper's own UserDefaults domain. The helper stores credentials and policies in its private Keychain namespaces.
- Main window close and main-app Command-Q leave the helper running.
- The helper menu opens the main app or quits both. No KeepAlive restart loop.
- Reconnect / Recover Helper restarts only IrnBru's job. A disconnect disables controls.

Quit IrnBru before rebuilding a signed bundle in place. If needed, unload only its
job with `launchctl bootout gui/$(id -u)/dev.mxcl.irnbru.engine`, then rebuild
and reopen. Leave Automic Vault’s services running. To disable helper startup at
login, turn off the checkbox before quitting. The launchd job remains available
for the rest of the login session.

## Measurement

The app logs snapshot round-trip duration under subsystem `dev.mxcl.irnbru`.
The helper logs readiness under `dev.mxcl.irnbru.helper`. Logs contain no
credentials or authorization history. Measure cold launch time, post-connect RSS/CPU and management round-trip latency separately from approval presentation and authorization latency.

The helper handles SIGTERM through the same shutdown action
as its menu item, allowing lifecycle testing without driving a windowless menu.

## Helper provisioning and safe staged builds

The build requires `IRNBRU_Helper_Developer_ID.provisionprofile` under
`~/Library/MobileDevice/Provisioning Profiles/`, or an explicit `IRNBRU_HELPER_PROFILE`.
Only the nested helper receives the profile and private IrnBru Keychain entitlement.
IrnBru keeps its Keychain data separate from Automic Vault’s credentials and policies.
`./Tests/Integration/test-keychain.sh` checks custody with synthetic data and removes its
probe and test value afterward. The profile itself is not committed.

Use `./Scripts/build-app.sh --stage` while the current installer remains enabled.
It creates a fresh signed bundle under `Build/staged.*/` without replacing the
bundle backing the running service. It does not activate that new build. The
ordinary build still refuses to overwrite a running or registered installation.

## IrnBru installation

`./Scripts/build.sh --install --run` builds and signs a staged bundle, installs
`/Applications/IrnBru.app`, and opens that exact app. On launch the app asks its enabled
privileged helper to refresh `/opt/bru/bin/bru`. Matching source, build tools, build settings,
and signing inputs reuse the last staged bundle after signature verification. An identical installed
app is left running. Use `--force` to bypass the build cache, including after
editing ignored dependency/build caches. On a changed build, the script quits the previous foreground app and installs
the replacement without sudo. Omit `--run` to open it later, or omit both flags
to build only. A running menu helper keeps its package connections during deployment.

Local app builds use Cargo’s incremental `local` profile in `Build/Cargo/local`.
`--force` bypasses signed bundle reuse and still lets Cargo reuse its compiled output.
GitHub Actions uses the fully optimized Rust release profile. The bundle builder
strips local and debug symbols from staged executables before Developer ID signing.

On launch, the app checks the enabled installer’s identity over authenticated XPC.
Its build fingerprint covers the privileged executables, daemon configuration and
packaged resources. A matching installer stays running. For an update, the installer
waits for the worker lock and then the publication lock. The app replaces the
registration, checks the new daemon’s fingerprint and then requests the CLI refresh.
First-time setup uses Enable Privileged Helper. macOS may request approval in System Settings.

The privileged installer publishes packages under `/opt/bru` through
`dev.mxcl.irnbru.bru-installer`. See [process ownership and signing identities](adr/0010-helper-owned-engine-and-mac-approvals.md).

## Command-line installation

On launch, IrnBru asks the enabled privileged helper to refresh `/opt/bru/bin/bru`.
The helper hardlinks a protected, root-owned bundled CLI when possible and copies
user-writable or cross-volume binaries into private staging. It verifies the
staged CLI’s signing identity and signature on every architecture before atomically
replacing the public command. An identical installed CLI keeps its inode.

Enabling or repairing the privileged helper from onboarding or Packages registers
the daemon and creates the protected `/opt/bru` prefix. After publishing the
verified CLI, the helper writes `/opt/bru/bin` to `/etc/paths.d/bru` for new
login shells. Launching IrnBru with the helper enabled repeats these checks.
An unrelated PATH entry is preserved and reported as a setup error.

```sh
/opt/bru/bin/bru list
/opt/bru/bin/bru install jq
/opt/bru/bin/bru install gh
```

Enable or Repair Privileged Helper in IrnBru first. CLI installations require review in
the app and the machine's configured authentication. The CLI runs without sudo.
Open a new login shell to use `bru` without its full path. Existing PATH ordering
still applies to `jq` and `gh`; use their absolute paths when verifying coverage.
The root Cargo workspace builds the app’s Rust CLI and preparation worker from
`Native/bru` with its default `integrated` feature. Cargo outputs go to
`Build/Cargo`. Run `cargo test --workspace --locked` from the checkout root. Use `bru plan FORMULA...` in debug builds to inspect resolution.
The gh Isotope takes precedence over the Homebrew bottle, including in dependency graphs.
`bru list` reads active links under `/opt/bru/opt` and `/opt/bru/bin` and displays versions from protected receipts.
Run `Tests/Integration/test-package-ipc.sh` with the current helper running to check the
CLI's restricted service and rejection paths.

## Full-bottle preparation boundary

Run `./Tests/Integration/test-full-bottle-preparation.sh` without sudo to prepare the full
zstd dependency closure and feed its Rust manifests into Swift validation and
sealing tests in temporary prefixes. It does not install those packages.

The app embeds a signed `bru-prepare` worker used only through daemon-owned,
isolated jobs. Developer-mode output does not authorize publication.

## Isolated general bottle installation

For a fresh development prefix, quit IrnBru and stop commands using `/opt/bru`,
then run `sudo bash Scripts/reset-irnbru-prefix.sh --apply`. This stops the root
installer and moves the old prefix into a root-owned `/opt/.bru-reset.*` backup;
it leaves `/opt/bru` absent. Credentials, policies, AV4 and the preparation account
are preserved. Do not launch package commands during this maintenance operation.
Open IrnBru and enable/update its installer to recreate the prefix and `bru` link.
The reset script without `--apply` is a dry run.

Build with `./Scripts/build.sh --install --run`, update the installer from the
app. The privileged installer creates
and validates its isolated preparation identity automatically on the first bottle
request. No preparation-account script is required. Apple Command Line Tools must
be installed at their standard location.

`bru install zstd` resolves the dependency closure and presents it for review in IrnBru.
After approval and the configured authentication, the worker downloads and prepares the bottles.
See [package compatibility](Packages/package-compatibility.md) for supported operations and configuration paths.

Run `./Tests/Integration/test-preparation-isolation.sh` to prove the real preparation account
can write its job but cannot read/write an otherwise-accessible external sentinel
or execute `/usr/bin/true`. The privileged helper creates or validates the account before starting a bottle
worker. Run the probe after preparing a Homebrew bottle through IrnBru. The probe
requires sudo to run as that account.
The current worker and approval contract is in [ADR 0048](adr/0048-approve-resolved-bottles-before-preparation.md).
`python3 Tests/Integration/test-preparation-profile.py --network` checks the shipped profile
without root, including system DNS, a connection to Homebrew's HTTPS endpoint,
signing, and denied external file access/execution. Omit `--network` when offline.

## Homebrew upgrades

Use `bru upgrade FORMULA...`, or select a Homebrew package in Packages and choose
Upgrade. IrnBru resolves and reviews the candidate and affected dependencies before preparation.
Use `bru upgrade` without names to check all installed packages for upgrades.

Run `swift test --scratch-path Build/swift-debug --filter IrnBruInstallationTests` for upgrade activation, interruption,
conflict, running-process and lazy dependency-load regression coverage.

## Script runner

The Cargo build of `bru` statically links the Swift snapshot runner through
`IrnBruScriptRunner`. Integrated builds require Xcode, Swift and this repository’s
Swift sources. The runner build cache lives in `Build/script-runner`.

The release builder uses the `# --- irnbru` script header. Automic Vault’s
`# --- automic-vault` header follows the same authorization rules. Editing a blessed
script changes its reviewed bytes and requires blessing it again.


## Publishing IrnBru

Run `Scripts/publish.sh --version 1.0.0` from a clean `main` at the same commit as
GitHub. The local script prepares release notes and dispatches the Release workflow
for that commit. The workflow signs and notarizes the DMG on an Apple Silicon
runner. It attaches the SPDX SBOM and checksums, attests the DMG and its SBOM, and
creates a draft. The local script checks the release digests, both attestations,
the notary ticket, and the files inside the DMG before asking to publish.
Use `Scripts/publish.sh --finish-version 1.0.0` to review a retained draft again.

Enable **Release immutability** in the GitHub repository settings and set
`IMMUTABLE_RELEASES_ENABLED=true` in the protected `release` environment. The
publisher checks the live repository setting before making a draft public.
It verifies the published release's immutable flag and GitHub release
attestation. GitHub applies the setting to future releases.

Configure the `release` environment for `main`. Set
`MACOS_DEVELOPER_ID_P12_BASE64`, `MACOS_DEVELOPER_ID_P12_PASSWORD`, and
`APPLE_PASSWORD` as secrets. Set `MACOS_PROVISIONING_PROFILE_BASE64` to the encoded
IrnBru helper profile and set `APPLE_USERNAME` and `APPLE_TEAM_ID` as variables.
GitHub requires Enterprise Cloud for artifact attestations in private repositories.

Bump the affected component versions in
[`component-versions.json`](../Scripts/internal/component-versions.json) when
changing their build inputs. The build seals the catalog into the app. Both the
workflow and the local publisher compare the candidate against the last public
release. The local check also runs when finishing a draft.

IrnBru checks for app updates on launch and once a day while the app is open.
**Check for Updates…** is available in the app menu and the menu-bar helper.
IrnBru checks that the release is immutable. AppUpdater verifies the GitHub
Actions build attestation and Developer ID before replacing and relaunching
the app.

To rehearse before enabling immutability, use
`Scripts/publish.sh --rehearsal --version X.Y.Z` for two increasing versions
above the latest stable release. Use `--rehearsal --finish-version X.Y.Z` to
resume a draft. The publisher verifies the build and SBOM attestations and
publishes a temporary prerelease without marking it as the latest release.
Rehearsal builds accept updates from mutable prereleases and check the same
build provenance and signing identity as production builds.

Install the first rehearsal DMG in `/Applications` on a disposable Mac.
Enable the privileged helper and install the reviewed AWS CLI. Publish the
second rehearsal and choose **Check for Updates…** in the first app. Confirm
the menu helper responds, the installer reports ready,
and `bru --version` and a package listing work from a fresh terminal.
Repeat with the AWS vendor version held at `2.39.3`. A re-signed launcher at the
same internal version should show no update. An internal bump should offer
**Update AWS Launcher** and clear the update after installation.
