# Development

Requires Apple Silicon, macOS 27+, Xcode with the macOS 27 SDK, and the AV Developer
ID signing identity. The app is AppKit-only; the Swift package has no dependencies.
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
GitHub CLI. The command is `/opt/av/av5/bin/gh`; invoke it explicitly. Removal and
updates remain disabled. Credential operations are not implemented.
See [stage-two validation](stage-2-validation.md) for outstanding privileged checks.
Unregister the installer before moving or rebuilding its bundle once enabled;
this development script refuses to replace a running installer.

## Lifecycle and isolation

- Main app: `com.automicvault.av5`; helper: `com.automicvault.av5.helper`.
- Management service and launch-agent label: `com.automicvault.av5.engine`.
- Transient bootstrap plist: `~/Library/Application Support/com.automicvault.av5/LaunchAgent.plist`.
- Login plist: `~/Library/LaunchAgents/com.automicvault.av5.engine.plist`.
- Startup preference: helper's own UserDefaults domain. No credential/policy store yet.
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
