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

App builds compile reviewed Isotope release pins. [Homebrew core review pins](Packages/package-compatibility.md#reviewed-release-pins) update independently. The helper downloads each Isotope when a user installs or updates it. Run `Isotopes/gh/prepare.py` before the signed gh artifact test. [Isotope releases](../Isotopes/README.md)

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
`dev.mxcl.irnbru.bru-installer`. See [process ownership and signing identities](ADR/0010-helper-owned-engine-and-mac-approvals.md).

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
The root Cargo workspace builds the CLI from `Native/bru-cli` and the preparation
worker from `Native/bru`. Both use `Native/bru-types`. Cargo outputs go to
`Build/Cargo`. Run `cargo test --workspace --locked` from the checkout root. Use `bru plan FORMULA...` in debug builds to inspect resolution.
The gh Isotope takes precedence over the Homebrew bottle, including in dependency graphs.
`bru list` reads active links under `/opt/bru/opt` and `/opt/bru/bin` and displays versions from protected receipts.
Run `Tests/Integration/test-package-ipc.sh` with the current helper running to check the
CLI's restricted service and rejection paths.

## Full-bottle preparation boundary

Run `./Tests/Integration/test-full-bottle-preparation.sh` without sudo to prepare the full
zstd dependency closure and feed its Rust manifests into Swift validation and
sealing tests in temporary prefixes. It does not install those packages.

The `bru-cli` Cargo package builds the terminal client. It sends package commands
over the authenticated package XPC service and presents results. The menu helper
owns the [signed catalog](Packages/package-compatibility.md#reviewed-release-pins)
and runs `bru-prepare --package-query` for read-only planning. Both the app
and CLI use that planner for update checks. The CLI submits mutations through
its existing connection protocol so approvals retain the original requester.

Only daemon-owned isolated preparation jobs can lead to installation.
Developer tools read the signed catalog from the checkout. Run them from the
repository root. Developer-mode output does not authorize publication.

## Check all core formulae without downloading bottles

From the repository root, fetch the bulk index once or use an existing copy.

```sh
mkdir -p Build
curl -fsS --compressed https://formulae.brew.sh/api/formula.json -o Build/formula.json
FORMULA_INDEX="$PWD/Build/formula.json" CORE_REPORT="$PWD/Build/core-report.json" \
  cargo test --locked --offline -p bru --lib audit_core_installs -- --ignored --nocapture
```

The test uses the checkout’s signed pins and plans each formula independently
with an empty inventory. Cargo needs cached dependencies for offline builds.
The daily workflow runs the same check. After writing the report, the test
fails if `eligible_blocked` lists any enabled macOS formula with a suitable
bottle that could not be planned. Read `blocked` for rejected roots
and their errors, `separate` for names routed to other installers or distributions,
and `passed` for roots that cleared bottle, dependency and post-install checks.
This cannot verify archive availability, extraction, relocation or link conflicts.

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
The current worker and approval contract is in [ADR 0048](ADR/0048-approve-resolved-bottles-before-preparation.md).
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


## Release checks for v0.3

On December 15, 2026, we tested two signed builds in
separate macOS 27.2 (26B123) Tart guests. Each started with Homebrew
and no IrnBru installation. The development app’s CDHash was
`fb613a0af84b85b1889ae24f6608287538feaf6f`. The [v0.2.0 release](https://github.com/irnbru-pm/irnbru/releases/tag/v0.2.0)
DMG matched the published SHA-256
`c89d5a86374c1744b7e158e6da2ce4bc59c53f886694470df8f7948bb1e6f8fa`.

### [Tap migration](https://github.com/irnbru-pm/irnbru/issues/5) · development build

Onboarding presented one review at a time. Canceling
`buildkite/buildkite/buildkite-agent@3` advanced to
`equinix-labs/otel-cli/otel-cli`. Approving its download and prepared
files advanced to `openai/tools/tart-guest-agent` with one install
recorded. Canceling that request completed the queue. The report listed
both cancellations under **Skipped by choice** and only otel-cli under
**Installed**. `bru list` confirmed version 0.4.5. Homebrew cleanup was
off and all three original kegs remained.

### [SSH enrollment and signing](https://github.com/irnbru-pm/irnbru/issues/16) · development build

Selecting an encrypted RSA key disabled import and displayed the supported
algorithms, location, key generation and passphrase instructions. After
importing a disposable encrypted Ed25519 key and enabling the agent,
`ssh-add -l` in the guest’s Terminal listed its fingerprint. A separate
remote login session was refused by the agent’s session check.

The guest’s loopback SSH server accepted the key after **Allow once**.
The client used batch mode, the public file as its only identity and the
configured IrnBru agent. A second login from herdr succeeded automatically
under a saved key-specific rule. Authorization History attributed the two
requests to Terminal and herdr respectively. The encrypted private file’s
SHA-256 remained unchanged.

### [herdr launcher attribution](https://github.com/irnbru-pm/irnbru/issues/50) · both builds

These results predate the removal of the global shell switch. See the
[current herdr rules](Integrations/verified-launchers.md#using-herdr).

In both guests, bru installed herdr 0.9.5 and the gh 2.103.3-irnbru.4
Isotope. The herdr preset enrolled `/opt/bru/pkg/herdr/0.9.5/bin/herdr`.
With **Allow shell-like intermediaries** enabled, a zsh pane ran
`gh pr list --repo irnbru-integration.invalid/fixture/repo` using the
synthetic Keychain fixture. The default policy required approval.

On the published build, the first request identified herdr and prompted.
Denying it stopped the command. After saving read-only access for herdr,
the identical request passed automatically. Authorization History showed
both decisions under herdr. The development build also allowed the read
under the saved rule. The reserved test hostname intentionally failed to
resolve after authorization. No real GitHub token or repository was used.

#### Source regression test

The preset and ancestry tests also passed against the v0.2.0 source
(`2f89ef7c`) and the development tree (`b2c652df`).

To repeat the check, start a disposable herdr session with `/bin/zsh`.
In a fresh, empty directory in a pane, run the following commands. The
named pipe keeps gh waiting for configuration before it can contact a server.

```sh
mkdir fixture
mkfifo fixture/config.yml
GH_CONFIG_DIR="$PWD/fixture" GH_HOST=localhost /opt/bru/bin/gh pr list --repo localhost/fixture/repo
```

From the checkout in another terminal, run
`IRNBRU_TEST_HERDR_GH_PID=<pid> swift test --filter herdr` with the PID of
that gh process. Stop the disposable session afterward.

With shell intermediaries disabled, the test found no herdr attribution.
Enabling them in the fixture matched the enrolled path. The read required
approval before the test added a read-only rule and passed automatically
after the rule was encoded and decoded.

## Publishing IrnBru

From a clean `main` that matches GitHub, review and bless the publisher with
`bru bless Scripts/publish.sh` after any script change. The publisher builds on the local Apple
Silicon Mac, notarizes the signed app and staples its ticket before creating
the DMG. It then signs, notarizes and staples the DMG and verifies the
published asset. Set `IRNBRU_NOTARY_PROFILE` to use a local notarytool Keychain
profile. The script can also use the IrnBru `apple-notarization` Keyring entry.

For a candidate, use the next numbered version, for example
`Scripts/publish.sh --version v1.0.0-rc.7`. This creates a GitHub
prerelease with `--latest=false`. Stable update checks exclude prereleases.
The app and helper on RC builds opt in to GitHub prereleases. Use the dot
before the candidate number so AppUpdater compares it numerically. Run
`Tests/Build/test-rc-updates.sh` after the debug Swift build to check release
selection and DMG matching against the revisions in `Package.resolved`.
Pass the previous and candidate DMG paths as arguments to also mount both
images, match the app and helper versions to their filenames and compare
Developer ID identities. This does not install either app.

The December 17 rehearsal used AppUpdater 4.2.2 and Version 2.2.1. All ten
update checks passed, including stable exclusion, rc.2 to rc.10, downgrade
prevention and the transition to final 1.0.0. The published 0.6.0 and local
signed 1.0.0-rc.1 images passed the mount and identity checks. Repeat with
the notarized candidate before final sign-off.
When ready for general availability, run `Scripts/publish.sh --version 1.0.0`.
The publisher compares components with the highest published RC, including
any promoted for wider testing. It marks 1.0.0 as GitHub's latest release,
so the [README download link](https://github.com/irnbru-pm/irnbru/releases/latest)
follows it. Use a new patch version for fixes, starting with
`Scripts/publish.sh --version 1.0.1`. The publisher reserves `--replace`
for 0.x. Existing Automic Vault 4 users keep their installation, credentials
and policies. Migration is a separate project.

The publisher runs `codex exec` read-only to draft release notes and identify
components that changed since the comparison tag. Set `IRNBRU_RELEASE_MODEL` to select a model or
`IRNBRU_RELEASE_NOTES_FILE` to supply your own notes.

The publisher also checks tracked build inputs and preserves existing bumps.
It commits [`VERSION`](../VERSION) and any required changes to
[`component-versions.json`](../Scripts/internal/component-versions.json)
together, then pushes the commit to `main` before building. The commit body
supplies the GitHub release notes. Rerunning at that commit reuses the notes
and versions. Local builds and `bru --version` also read `VERSION` at build time.

**Check for Updates…** is available in the app and status-bar menus. The helper
checks one minute after startup and daily afterward, including when the app
window is closed. When it finds a release, it adds **Update IrnBru** with the version
above **Quit**. AppUpdater verifies the downloaded app's Developer ID signing
identity before replacing and relaunching IrnBru.
