# Stage 1 validation — 2026-11-03

Host: Apple Silicon, macOS 27.0.1, Xcode 27.2, Swift 6.4.2.
Local Developer ID-signed arm64 build, Hardened Runtime, no debug entitlement.

## Completed

- Five Swift tests pass: protocol mismatch rejects before mutation, failed startup
  persistence leaves the model unchanged, malformed/oversized/incompatible
  snapshots fail, signing requirements parse and reject the test host, and the
  LaunchAgent uses isolated names with RunAtLoad and no KeepAlive.
- Signed IPC probe: ad-hoc client rejected; correct team/wrong role rejected;
  correct role with get-task-allow rejected; correct signed role accepted;
  unsupported protocol rejected. The positive probe is signed with the AV key
  solely for the test and removed afterward.
- AppKit UI visibly connects to the helper and displays its actual PID/state.
  Login startup toggles remove/restore only AV5's plist without stopping the job.
- Closing the main window and main-app Command-Q leave the helper alive.
- Deliberately stall the helper with SIGSTOP, then use the UI recovery action:
  a new helper connects. Kill it with SIGKILL: UI reports unavailable and disables
  startup control; recovery restores connection.
- SIGTERM invokes the same helper shutdown action as its menu item; both AV5
  processes exit and the launchd job remains stopped. av4's PID remains unchanged.
- The existing av4 app remains running throughout. No av4 credential, policy,
  relay enrollment, PATH command, or package installation was touched.
- Patched gh fork: `go test ./internal/keyring` passes. Preparation is idempotent.
- Code signature verification and `git diff --check` pass.

## Initial measurements

Single development-host observations, not a benchmark or a product speed claim:

- App-delegate initialization to first authenticated snapshot: 392 ms.
- First connection snapshot round trip, including helper startup: 181 ms.
- Warm signed-probe snapshot round trip: 14 ms.
- Idle process sample: main app 93,648 KiB RSS, helper 56,528 KiB RSS, both 0.0%
  sampled CPU. RSS and CPU vary with observation and OS caching.

No approval presentation or credential-authorization latency exists to measure
in this stage. Later measurements must use comparable signed builds and workloads.

## Limits

Not notarized or distributed. Actual logout/login was not exercised; plist
installation/removal and launchd startup/recovery were checked in the current
session. The windowless menu helper could not be selected by the UI automation
provider; its shared Quit handler was exercised through SIGTERM instead of a
physical menu click. VoiceOver navigation still needs a dedicated manual pass;
standard AppKit controls expose labels in the accessibility tree.

Stage 1 has no credential endpoint, privileged installer, real policy store,
remote enrollment, or approval windows. The gh source clone is isolated to AV5
but not installed or usable as its credential integration yet.
