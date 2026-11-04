# Stage two validation

Stage two implements initial installation of the gh Isotope through an isolated
root installer. Removal and updates are unavailable, per [ADR 0014](adr/0014-stage-two-install-only-authority.md).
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
These probes cover management IPC, not the unregistered root endpoint.

The running AppKit window shows the connected helper, an unavailable installer,
a disabled Install button, Refresh, and Enable Installer. Visual inspection
confirmed the controls and explanatory text are visible. There is no Remove
control. All 21 Swift tests pass (14 installation, seven core).

Registration was exercised on November 4, 2026. A fresh service reported
`notFound`, which the original button mistakenly skipped. The action now attempts
registration for both missing-registration states. macOS created a pending
approval record while throwing EPERM; the action now recognizes that resulting
state and opens System Settings. The Automic Vault 5 background activity switch
is visible and off, awaiting user approval. An older status response cannot
overwrite registration feedback.

## Outstanding privileged validation

macOS administrator approval is required before the LaunchDaemon can run. Until
that approval, this stage is not considered validated end to end. Verify:

- Registration, authenticated helper-to-daemon IPC, and rejection of unsigned,
  wrong-role, and debug-entitled clients against the live privileged endpoint.
- Initial installation and `/opt/av/av5/bin/gh --version`.
- Root ownership and denial of ordinary-user modification of the generation,
  command link, and their parent directories.
- Failure preservation, service restart, and status after an interrupted install.
- Explicit removal rejection without changing files, including while gh runs.

The locally signed build is not notarized. Registration behavior must be checked
on the actual machine; signing verification alone does not establish successful
SMAppService registration. Existing av4 processes and installations are untouched.
No process-scan or chmod-based claim of race-free removal is made.
