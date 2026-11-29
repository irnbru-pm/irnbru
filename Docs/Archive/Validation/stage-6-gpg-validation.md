# Stage 6b: GPG Signing Gate

Implemented in a separate increment after SSH. The signed Git adapter returns
only detached signatures; private keys stay in the helper/verified signing-child
flow described in [ADR 0020](../../adr/0020-helper-owned-gpg-signing.md).

## Delivered

- Multiple signing credentials. Generate an Ed25519 signing key or
  import an armored private key with an optional passphrase. Public-key copy.
- Verified Launchers use the first key by default. An exact launcher rule can
  select another key independently of signing policy. Missing selected credentials fail closed.
- Shared approval notifications, details, gate settings, per-machine Touch ID,
  and existing task-scoped temporary grants. Approval Required is the default.
- Live signed XPC peer verification, exact bundled adapter path, bounded payload,
  immutable digest/context, cancellation, and authority rechecks after signing.
- AV4 and global Git settings remain untouched. Explicit repository configuration
  selects AV5's `av-gpg`; non-signing operations delegate to GnuPG.

## Validation on 2026-11-05

- Swift release tests: 28 installation, 7 core, 32 authorization tests passed.
- Rust OpenPGP tests: 4 passed, including independent GnuPG verification.
- A real disposable Git commit signed through the running signed helper and
  passed `git verify-commit` using an isolated GnuPG keyring.
- Signed adapter copied outside the expected bundle path was rejected. Removing
  its signature prevented execution on this Mac; no signature was returned.
- Deny returned exit 1 and zero signature bytes. Terminating a pending adapter
  returned no signature and removed the pending approval from the UI.
- Malformed processor requests, invalid keys, and invalid base64 failed with a
  fixed diagnostic and no signature.
- The generation form accepted both fields and Tab navigation; cancelled without
  modifying the fixture. Existing SSH/AWS credentials and policies were preserved.
- Strict deep bundle verification passed. Private Keychain isolation probes cover
  the main app, installer, gh, AWS launcher, SSH processor, GPG adapter and processor.

The full human-approved signing/Touch ID path with a user's own GPG key remains a
manual check. The automated Git demonstration used a disposable key and a
fixture-only automatic signing policy. Neither fixture key nor policy is retained.

## Reproduce

`bash Scripts/test-gpg-fixture.sh seed` refuses to overwrite existing GPG state.
Restart the staged helper after seeding, then run:

```sh
python3 Scripts/test-gpg-signing.py '/path/to/Automic Vault 5.app'
```

For approval/denial testing, run `bash Scripts/test-gpg-fixture.sh require-approval`
and restart the helper. When finished, stop the helper, run
`bash Scripts/test-gpg-fixture.sh cleanup`, and restart it. Cleanup refuses a
configuration that no longer has the disposable fixture marker.

For a real key, use the GPG Signing section to import/generate it, copy the public
key into the verifier's account, and select the displayed adapter path using
repository-local `git config gpg.program`. Set `gpg.format` to `openpgp`; an explicit
`git commit -S` requests approval. Do not change global Git settings just to test
AV5 alongside AV4.
