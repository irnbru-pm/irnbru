# Stage two validation

Stage two implements initial installation of the gh Isotope through an isolated
root installer. Removal and updates are unavailable, per [ADR 0014](adr/history/0014-stage-two-install-only-authority.md).
Credential operations are not implemented.

## Automated checks

`prepare-gh.sh` builds the pinned, locally patched AV fork for Darwin arm64,
signs it with the AV Developer ID and hardened runtime, and generates the compiled
catalog. `swift test` checks its actual digest and signature alongside filesystem
fixtures for publication, wrong bytes/digest, signature failure, symlink redirection,
command conflicts, unsafe modes/ACLs, serialized mutation, interrupted publication,
corrupt generations, and removal refusal. The five stage-one core tests also pass.

The filesystem fixtures run unprivileged with an injected owner and signature
verifier. The production initializer always requires root and the fixed prefix;
no destination or verifier is configurable through IPC. The actual signed catalog
artifact is checked separately without the injected verifier.

## Signed build and UI checks

On the development Mac, the release app passes deep/strict code-signature
verification. The embedded artifact reports `gh version 2.103.3 (Automic Vault
Isotope)`. The installer refuses direct execution as an ordinary user. The
management IPC probe rejects unsigned, wrong-role, and debug-entitled clients;
the proper app role connects and an unsupported protocol version is refused.
The separate installer probe below covers the privileged endpoint.

Before registration, the AppKit window showed the connected helper, an unavailable
installer, a disabled Install button, Refresh, and Enable Installer. Visual inspection
confirmed the controls and explanatory text are visible. There is no Remove
control. All 21 Swift tests pass (14 installation, seven core).

Registration was exercised on November 4, 2026. A fresh service reported
`notFound`, which the original button mistakenly skipped. The action now attempts
registration for both missing-registration states. macOS created a pending
approval record while throwing EPERM; the action now recognizes that resulting
state and opens System Settings. The Automic Vault 5 background activity switch
was visible and off until the user approved it. An older status response cannot
overwrite registration feedback.

## Live privileged validation — November 4, 2026

After the user approved background activity, launchd reported the installer
running. The app reported gh installed. `/opt/av/av5/bin/gh --version` reports
2.103.3 (Automic Vault Isotope). Its bytes match the bundled catalog artifact and
strict code-signature verification succeeds. The generation and command-link
parents are root-owned and deny ordinary-user writes; opening the executable for
writing fails with permission denied. No write was performed.

`Scripts/test-installer-ipc.sh` verifies the live daemon rejects ad-hoc clients,
the signed main-app role (only the helper is eligible), and the helper role with
debugger entitlement. A temporary probe signed as the helper connects, reads the
installed status, receives rejection for an invalid payload/digest and for
removal, and reads the unchanged installed status afterward. The script deletes
its temporary signed probe on exit. It requires the developer signing key and an
already enabled installer with gh installed.

Initial installation and the live service boundary are validated. Interrupted
publication and failure preservation have filesystem-fixture coverage; deliberate
root-daemon termination during publication has not been tested. No claim of
race-free update/removal is made: both operations remain unavailable.

The locally signed build is not notarized. Registration and execution succeeded
on this development Mac; distribution/notarization remains separate validation.
Existing av4 processes and installations are untouched.
