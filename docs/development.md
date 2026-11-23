# Development

Product identities now use `dev.mxcl.irnbru`; see [ADR 0040](adr/0040-irnbru-product-identities.md).
The renamed helper needs its own Developer ID provisioning profile and starts
with a separate Keychain namespace. Existing AV4/IrnBru data is preserved, not imported.

Requires Apple Silicon, macOS 27+, Xcode with the macOS 27 SDK, and the AV Developer
ID signing identity. The app is AppKit-only; the authorization module uses the same GraphQL parser
as av4.
Use the relevant Axiom skills for macOS, concurrency, security, testing, and UI work.

```sh
./scripts/prepare-gh.sh
swift test
./scripts/build.sh --install --run
./scripts/test-ipc.sh
```

The build produces a locally signed, not notarized, application. Signing defaults
to `Developer ID Application: Max Howell (ZU76A67LGU)`; `IRNBRU_SIGNING_IDENTITY` may
select another identity from that team. XPC deliberately does not accept ad-hoc
signing or arbitrary developer teams. The IPC test temporarily signs a probe as
the app role using that same private key, then removes it. Run it only with the
stage-one helper running; it tests management connectivity, not secret access.

The build downloads the exact signed gh release pinned in
Isotopes/gh-release.json, verifying size, digest, Developer ID identity,
Hardened Runtime, entitlements and architecture. Cached bytes are reverified.
It neither rebuilds nor re-signs gh; Go is needed only for Isotope development,
not an ordinary app build. Tests require that artifact; run prepare-gh.sh first.
The source submodule remains pinned to the release commit for audit/development.
See [Isotopes](../Isotopes/README.md). The build itself does not install gh or
alter PATH.

Open the app and choose Enable Privileged Helper. macOS requires administrator approval
for its root LaunchDaemon. Approve it in System Settings, then Refresh and Install
GitHub CLI. The command is `/opt/bru/bin/gh`; invoke it explicitly. Its existing
credential gates and retained-generation updates remain available. Homebrew bottles support initial installation and reviewed upgrades. Removal and cleanup remain disabled.
See [irnbru integration](irnbru-integration-plan.md) for current delivery status.
The build script keeps an unchanged registered installer running. If privileged
inputs change, it requests administrator authentication before replacing it.

## Lifecycle and isolation

- Main app: `dev.mxcl.irnbru`; helper: `dev.mxcl.irnbru.helper`.
- Management service and launch-agent label: `dev.mxcl.irnbru.engine`.
- Transient bootstrap plist: `~/Library/Application Support/dev.mxcl.irnbru/LaunchAgent.plist`.
- Login plist: `~/Library/LaunchAgents/dev.mxcl.irnbru.engine.plist`.
- Startup preference: helper's own UserDefaults domain. Credentials and policies remain in the helper’s existing private Keychain namespaces.
- Main window close and main-app Command-Q leave the helper running.
- The helper menu opens the main app or quits both. No KeepAlive restart loop.
- Reconnect / Recover Helper restarts only IrnBru's job. A disconnect disables controls.

Quit IrnBru before rebuilding a signed bundle in place. If needed, unload only its
job with `launchctl bootout gui/$(id -u)/dev.mxcl.irnbru.engine`, then rebuild
and reopen. Do not unload av4's services. To remove the scaffold's automatic login
startup, turn off the checkbox before quitting; the launchd job remains usable in
that login session and can be booted out separately.

## Measurement

The app logs snapshot round-trip duration under subsystem `dev.mxcl.irnbru`.
The helper logs readiness under `dev.mxcl.irnbru.helper`. Logs contain no
credentials or authorization history. Capture cold launch wall time, post-connect
RSS/CPU, and management round-trip latency on the same machine before comparing
later stages. Approval presentation and authorization latency cannot be measured
until those features exist; do not substitute snapshot latency for them.

See [stage-one validation](stage-1-validation.md) for checks, measurements, and
explicit test limits. The helper handles SIGTERM through the same shutdown action
as its menu item, allowing lifecycle testing without driving a windowless menu.

## Helper provisioning and safe staged builds

The build requires `IRNBRU_Helper_Developer_ID.provisionprofile` under
`~/Library/MobileDevice/Provisioning Profiles/`, or an explicit `IRNBRU_HELPER_PROFILE`.
Only the nested helper receives the profile and private IrnBru Keychain entitlement.
`./scripts/test-keychain.sh` checks custody with synthetic data and removes its
probe and test value afterward. The profile itself is not committed.

Use `./scripts/build-app.sh --stage` while the current installer remains enabled.
It creates a fresh signed bundle under `build/staged.*/` without replacing the
bundle backing the running service. It does not activate that new build. The
ordinary build still refuses to overwrite a running or registered installation.

## IrnBru installation

`./scripts/build.sh --install --run` builds and signs a staged bundle, installs
`/Applications/IrnBru.app`, refreshes `/opt/bru/bin/bru` when needed, and opens
that exact app. Identical source, toolchain, signing profile and build environment
reuse the last staged bundle after signature verification. An identical installed
app is left running. Use `--force` to bypass the build cache, including after
editing ignored dependency/build caches. Changed app bundles stop the previous
user app/helper before replacement. Omit `--run` to install without opening; omit both flags
to build only. An unchanged installer stays running without administrator
access: the build compares signed privileged code, launch configuration, resource
contents, links and permissions. It preserves the running executable's file
identity and verifies the complete replacement bundle before activation.
Signing timestamps alone do not count as code changes; unchanged AWS launcher
signatures are reused so they do not generate spurious catalog updates.

For an enabled installer with changed or unverifiable inputs, the script waits for
active package preparation and writes, uses sudo to stop the old daemon, then
re-registers the installed helper and verifies an authenticated catalog request.
This also runs with `--install` alone. If macOS requires approval, the app opens
System Settings. First-time setup still uses Enable Privileged Helper.
This changes only development deployment; package authorization is unchanged.
Run `python3 scripts/test-installer-unchanged.py` for the restart-decision checks.

Packages install into `/opt/bru` through the separate
`dev.mxcl.irnbru.bru-installer` service. Older daemons cannot satisfy this
endpoint. Existing `/opt/irnbru` and `/opt/av/av5` installations are left alone;
install jq, gh, and AWS afresh as needed. Credentials and policies retain their
existing identities. No package files or receipts are migrated.

## Command-line installation

The privileged helper creates `/opt/bru/bin/bru` on its first request, pointing
to the signature-verified bundled client.

`build.sh --install` also runs `./scripts/install-cli.sh`; you can run the latter
separately as your normal user. It skips sudo and all writes when the installed
command links to `/Applications/IrnBru.app/Contents/MacOS/bru`, the bundled client
passes signature verification, and the protected directories and PATH entry are
correct. Otherwise it asks for sudo, creates that symlink at `/opt/bru/bin/bru`,
and adds `/opt/bru/bin` to `/etc/paths.d/bru`. App updates automatically update
the CLI; moving or deleting the app breaks the link. Setup migrates known old
CLI generation links without deleting their payloads. It refuses to replace a
standalone irnbru command or unrelated PATH file.

```sh
/opt/bru/bin/bru list
/opt/bru/bin/bru install jq
/opt/bru/bin/bru install gh
```

Enable or Repair Privileged Helper in IrnBru first. CLI installations require review in
the app and the machine's configured authentication. The CLI runs without sudo.
Open a new login shell to use `bru` without its full path. Existing PATH ordering
still applies to `jq` and `gh`; use their absolute paths when verifying coverage.
The app embeds the actual Rust `bru` crate from the pinned vendor tree, built with
`--features integrated`. It retains bru command normalization and broad core
resolution (inspectable with `bru plan FORMULA...` in debug builds only), with an explicit gh Isotope override even in
dependency graphs. `bru list` reads the existing protected publisher's inventory.
Initial publication supports jq, gh and supported general bottles; unsupported mutations never call
the standalone manager. The original setuid binary and worker are not shipped.
The target layout and remaining work are in ADR 0028. System etc/var relocation
is enabled for the integrated preparation library, not retroactively applied to
existing packages. jq now uses this general preparation and publication path;
its old bundled artifact and publisher are removed (ADR 0032).
Run `scripts/test-package-ipc.sh` with the current helper running to check the
CLI's restricted service and rejection paths.

## Full-bottle preparation boundary

Run `./scripts/test-full-bottle-preparation.sh` without sudo to prepare the full
zstd dependency closure and feed its Rust manifests into Swift validation and
sealing tests in temporary prefixes. It does not install those packages.

The app embeds a signed `bru-prepare` worker used only through daemon-owned,
isolated jobs. Developer-mode output is not authorization to publish.
[ADR 0029](adr/0029-full-bottle-preparation-and-generation-sealing.md) records the
format and per-bottle limits; ADR 0030 adds job isolation and approved activation.

## Isolated general bottle installation

For a fresh development prefix, quit IrnBru and stop commands using `/opt/bru`,
then run `sudo bash scripts/reset-irnbru-prefix.sh --apply`. This stops the root
installer and moves the old prefix into a root-owned `/opt/.bru-reset.*` backup;
it leaves `/opt/bru` absent. Credentials, policies, AV4 and the preparation account
are preserved. Do not launch package commands during this maintenance operation.
Open IrnBru and enable/update its installer to recreate the prefix and `bru` link.
The reset script without `--apply` is a dry run.

Build with `./scripts/build.sh --install --run`, update the installer from the
app. The CLI is refreshed by the build script. The privileged installer creates
and validates its isolated preparation identity automatically on the first bottle
request. No preparation-account script is required. Apple Command Line Tools must
be installed at their standard location.

`bru install zstd` prepares the complete closure without installation authority,
then presents one concrete review in IrnBru. Canceling publishes no command links.
Approving uses the existing per-Mac authentication setting. `bru list` includes
general installed generations (including jq) alongside the existing gh publisher.
Supplied configuration and data remain protected inside each package generation
as `etc.example` and `var.example`, without public prefix links. Copy them to `/etc` or `/var`
yourself if a tool needs them there; installation never populates those system
locations. Runtime path relocation still targets `/etc` and `/var`.
Initial general installs reject hooks, conflicts and unsupported relocation
rather than falling back to the standalone manager.

Run `./scripts/test-preparation-isolation.sh` to prove the real preparation account
can write its job but cannot read/write an otherwise-accessible external sentinel
or execute `/usr/bin/true`. The probe is not shipped. This check requires the
account setup and sudo; ordinary unit tests cannot establish the OS sandbox.
The worker and approval contract is in [ADR 0030](adr/0030-isolated-bottle-installation-jobs.md).
`python3 scripts/test-preparation-profile.py --network` checks the shipped profile
without root, including system DNS, a connection to Homebrew's HTTPS endpoint,
signing, and denied external file access/execution. Omit `--network` when offline.

## Homebrew upgrades

Use `bru upgrade FORMULA...`, or select a Homebrew package in Packages and choose
Upgrade. This resolves a new candidate in an isolated job, then reviews old/new
versions, dependency generations and retired public links. Every upgrade requires
approval; update checks and automatic Isotope policies do not grant it.
Running tools defer activation. Old payloads remain; a retired command link can
be removed when the new package no longer provides it. gh/AWS use their existing
tool-specific update controls. `bru upgrade` without names and automatic Homebrew
updates are not implemented.

Run `swift test --filter IrnBruInstallationTests` for upgrade activation, interruption,
conflict, running-process and lazy dependency-load regression coverage.

## IrnBru name migration

Swift modules, products and source/test directories now use `IrnBru` instead of
`AV5`; the native key processors use `irnbru-gpg-key` and `irnbru-ssh-key`.
Bundle executable paths and build/probe scripts follow those names. The existing
`dev.mxcl.irnbru` signing, IPC and Keychain identities are unchanged.

`IRNBRU_SIGNING_IDENTITY` and `IRNBRU_HELPER_PROFILE` take precedence over the
legacy `AV5_*` overrides, which remain accepted. Both prefixes affect the build
cache. Deployment recognizes both generations of process names.

New scripts, including the release builder, use `# --- irnbru`. Existing
`# --- automic-vault` declarations retain
the same parsing and authorization rules. Changing a script's header changes its
bytes and requires reviewing/blessing the changed script again.

The SSH agent now uses `~/.local/share/irnbru/ssh-agent.sock`. When an enabled
agent starts, the existing SSH configuration writer updates an exact, unedited
leading IrnBru block containing the old socket path and preserves a backup.
Edited or moved blocks fail closed; custom `IdentityAgent` settings outside that
managed block must be updated manually.

New AWS launchers advertise support for `--irnbru-credentials`. The helper
continues generating `--av5-credentials` for retained launchers, and recognizes
both exact invocations without relaxing signature or ancestry checks. AWS role
session names now start with `irnbru-`; external policies or audit filters that
match `automic-vault-*` need updating before deployment.

Script commands run inside `bru` from PATH. Its Cargo build statically links the
existing Swift snapshot runner through `IrnBruScriptRunner`; no runner executable
is shipped.
Integrated Cargo builds therefore require Xcode/Swift and this repository’s Swift
sources; their separate cache lives in `.build/script-runner`.
Rebuild and install the app before using the updated release builder, then bless
its changed contents again. Git configurations pointing inside the IrnBru helper bundle
should set `gpg.program` to `/Applications/IrnBru.app/Contents/MacOS/bru-gpg`.
The inherited Isotope manifest filename,
predecessor cleanup identifiers, AV4 import checks, historical decisions and
upstream attribution remain intentional. This completes the internal naming
work deferred by ADR 0040; it does not import predecessor credentials or policy.
