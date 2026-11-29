# Stage 6a: SSH Agent Gate

Historical validation of the original custody implementation follows.
Current enrollment uses [file-backed keys](../../adr/0049-file-backed-ssh-keys.md):
a table of `~/.ssh` keys and Import Passphrase, with no new private-key custody.

Implemented independently of GPG signing. The signed app exposes enable/disable,
key generation, OpenSSH key-file import with optional passphrase, public-key copy,
rename/removal, and independent gate settings for each key. The agent starts off;
AV4 and `~/.ssh/config` remain unchanged. The socket is
`~/.local/share/automic-vault5/ssh-agent.sock`.

Validation on the development Mac:

- Swift tests cover catalog decoding, duplicate keys, unsafe names, key selection,
  authentication classification and restricted policy choices, alongside existing
  authorization, AWS, update and installation tests.
- Seven ported Rust tests verify generated keys, all supported algorithms,
  signature/key/payload binding, host-bound authentication (including host
  certificates), public enumeration, malformed/truncated requests, unsupported
  algorithms and arbitrary-signing rejection.
- A signed app and helper served a disposable, never-enrolled test key. An
  independent Python Ed25519 verifier accepted the live agent's signature of the
  exact authentication packet. Unsupported mutation/extension requests, trailing
  bytes, unknown flags and SSHSIG payloads returned agent failure.
- The default-approval fixture displayed the exact payload/key digests and live
  Codex ancestry. Clicking Deny returned agent failure with no signature.
  Disconnecting before approval left no pending request.
- The signed SSH key processor has no Keychain entitlement; the private-group
  access rejection probe passes for its identity and all other unentitled roles.
  The helper verifies the processor's live identity before passing private bytes.
- Test catalog, key and policy were removed. No real SSH key or remote account was
  used; AWS credentials and AV4 were preserved.

Test entry points:

```
swift test
cargo test --locked --manifest-path Native/SSHKey/Cargo.toml
bash Scripts/test-keychain.sh
bash Scripts/test-ssh-fixture.sh seed
# Restart the signed helper to load the isolated fixture, then:
python3 Scripts/test-ssh-agent.py
bash Scripts/test-ssh-fixture.sh cleanup
# Restart again; the agent returns to disabled with no keys.
```

Fixture seeding refuses any pre-existing SSH catalog. Cleanup refuses a catalog
other than the single fixed disposable fixture. Protocol verification uses Python
`cryptography`; the production app has no Python dependency.

Remaining hardware/user checks: create or import a real key through the UI,
authenticate its management action with Touch ID, enable the agent, install its
public key on a chosen server, and perform an actual SSH login. Remote approvals,
Blessing-derived authority, and GPG signing belong to later increments; this gate
accepts no caller-supplied claims for them. Adversarial disconnect, key/policy
mutation and helper shutdown are enforced by revalidation; broader race/stress
coverage remains part of the final product audit.

SSH import UI regression: reproduced file selection silently returning to the
main window while the open-panel completion still had an attached sheet. Queuing
the next sheet through AppKit fixes the transition. Live UI checks verified a
disposable public key shows an explanation and a disposable OpenSSH private key
opens the name/passphrase form. Cancel saved no credential.

Real-host validation: the user imported their Ed25519 key and enabled AV5's
agent. A fresh connection to their chosen host, with SSH multiplexing disabled
and the AV5 IdentityAgent selected explicitly, offered the agent key, displayed
an AV5 approval, authenticated using publickey after user approval, and ran
`true` with exit status 0. No remote files or settings were changed.
