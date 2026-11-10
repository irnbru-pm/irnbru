# Development

Requires Apple Silicon, macOS 27+, Xcode with the macOS 27 SDK, and the AV Developer
ID signing identity. The app is AppKit-only; the authorization module uses the same GraphQL parser
as av4.
Use the relevant Axiom skills for macOS, concurrency, security, testing, and UI work.

```sh
./scripts/prepare-gh.sh
swift test
./scripts/build-app.sh
open 'build/Automic Vault 5.app'
./scripts/test-ipc.sh
```

The build produces a locally signed, not notarized, application. Signing defaults
to `Developer ID Application: Max Howell (ZU76A67LGU)`; `AV5_SIGNING_IDENTITY` may
select another identity from that team. XPC deliberately does not accept ad-hoc
signing or arbitrary developer teams. The IPC test temporarily signs a probe as
the app role using that same private key, then removes it. Run it only with the
stage-one helper running; it tests management connectivity, not secret access.

The gh submodule remains pinned to its published AV revision, with a tracked AV5
patch applied locally. See [Isotopes](../Isotopes/README.md). The build embeds the signed gh artifact and generates its exact catalog digest.
Go 1.27+ is required. Tests require that artifact; run `prepare-gh.sh` first.
The build itself does not install gh or alter PATH.

Open the app and choose Enable Installer. macOS requires administrator approval
for its root LaunchDaemon. Approve it in System Settings, then Refresh and Install
GitHub CLI. The command is `/opt/irnbru/bin/gh`; invoke it explicitly. Its existing
credential gates and retained-generation updates remain available. jq supports
initial installation only. Removal and cleanup remain disabled.
See [irnbru integration](irnbru-integration-plan.md) for current delivery status.
Unregister the installer before moving or rebuilding its bundle once enabled;
this development script refuses to replace a running installer.

## Lifecycle and isolation

- Main app: `com.automicvault.av5`; helper: `com.automicvault.av5.helper`.
- Management service and launch-agent label: `com.automicvault.av5.engine`.
- Transient bootstrap plist: `~/Library/Application Support/com.automicvault.av5/LaunchAgent.plist`.
- Login plist: `~/Library/LaunchAgents/com.automicvault.av5.engine.plist`.
- Startup preference: helper's own UserDefaults domain. Credentials and policies remain in the helper’s existing private Keychain namespaces.
- Main window close and main-app Command-Q leave the helper running.
- The helper menu opens the main app or quits both. No KeepAlive restart loop.
- Reconnect / Recover Helper restarts only AV5's job. A disconnect disables controls.

Quit AV5 before rebuilding a signed bundle in place. If needed, unload only its
job with `launchctl bootout gui/$(id -u)/com.automicvault.av5.engine`, then rebuild
and reopen. Do not unload av4's services. To remove the scaffold's automatic login
startup, turn off the checkbox before quitting; the launchd job remains usable in
that login session and can be booted out separately.

## Measurement

The app logs snapshot round-trip duration under subsystem `com.automicvault.av5`.
The helper logs readiness under `com.automicvault.av5.helper`. Logs contain no
credentials or authorization history. Capture cold launch wall time, post-connect
RSS/CPU, and management round-trip latency on the same machine before comparing
later stages. Approval presentation and authorization latency cannot be measured
until those features exist; do not substitute snapshot latency for them.

See [stage-one validation](stage-1-validation.md) for checks, measurements, and
explicit test limits. The helper handles SIGTERM through the same shutdown action
as its menu item, allowing lifecycle testing without driving a windowless menu.

## Helper provisioning and safe staged builds

The build requires `Automic_Vault_5_Helper_Developer_ID.provisionprofile` under
`~/Library/MobileDevice/Provisioning Profiles/`, or an explicit `AV5_HELPER_PROFILE`.
Only the nested helper receives the profile and private AV5 Keychain entitlement.
`./scripts/test-keychain.sh` checks custody with synthetic data and removes its
probe and test value afterward. The profile itself is not committed.

Use `./scripts/build-app.sh --stage` while the current installer remains enabled.
It creates a fresh signed bundle under `build/staged.*/` without replacing the
bundle backing the running service. It does not activate that new build. The
ordinary build still refuses to overwrite a running or registered installation.

## Fresh irnbru prefix

The new installer uses `/opt/irnbru` and a separate LaunchDaemon service
`com.automicvault.av5.irnbru-installer`; it cannot fall back to the old prefix.
Do not copy old receipts or create a compatibility symlink.

Quit AV5 from its menu bar and stop commands using either managed prefix. From
the checkout, preview the reset with `bash scripts/reset-irnbru-prefix.sh`, then
run `sudo bash scripts/reset-irnbru-prefix.sh --apply` when ready. This deletes
`/opt/irnbru` and `/opt/av/av5`, not `/opt/bru` or AV4. Keychain credentials and
policies remain. Do not launch tools during the reset.

Open the newly staged app, choose Enable / Update Installer on a tool page,
approve any required macOS registration, then install jq and GitHub CLI again.
AWS must also be reinstalled before its existing credentials can be used through
the new managed path. No authentication namespaces or Secret values are migrated.
