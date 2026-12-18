# GPG signing

| macOS packaging | Details |
| --- | --- |
| What IrnBru runs | Git invokes `bru`, which forwards to the IrnBru-signed `bru-gpg` adapter. The helper owns the signing key and returns a detached OpenPGP signature. |
| Upstream signature | GPG Suite offers a separate macOS distribution of GnuPG. In build 3633n the installer inside the disk image is notarized and signed by Developer ID Installer: GPGTools GmbH (team `PKV8ZPD836`). [GPG Suite installer](https://gpgtools.org/installer/index.html) |
| Why this integration | Git’s `gpg.program` setting lets IrnBru supply a signer that binds approval to the exact payload and key. Ordinary GnuPG remains available for public-key import and signature verification. [Signing design](../ADR/0020-helper-owned-gpg-signing.md) |

IrnBru supplies Git with detached OpenPGP signatures for commits and tags.
Open **GPG Signing** in IrnBru. Under **Signing Keys**, click **+** to generate an Ed25519
signing key with your name and email, or import an armored OpenPGP private key
and its passphrase if encrypted. Both actions add a new row to the signing keys table.
To delete a key, select its row, click **−**, and confirm. This also clears its automatic signing assignments.
IrnBru exports only public keys. Keep a separate backup of any key you import.

## Sign and verify a commit

Run these commands in the repository you want to configure:

```sh
git config --local gpg.format openpgp
git config --local gpg.program bru
git commit -S
```

Stage the changes you want to commit first. Review the signing request in
IrnBru. To sign a tag, use `git tag -s TAG` with your chosen tag name.
To sign every commit in this repository, set `git config --local commit.gpgsign true`.

Choose **Copy Public Key** for the signing key. On the verifying Mac, import
that public key into GnuPG (on the same Mac, use `pbpaste | gpg --import`
immediately after copying). Run `git verify-commit HEAD` or
`git verify-tag TAG`. Verification and key inspection use the ordinary
`gpg` executable on your PATH. A remote service verifying signatures also
needs the corresponding public key.

## Key selection and approval

Git can request a specific OpenPGP key before the signing program runs.
Replace `<fingerprint>` with the key’s OpenPGP fingerprint in either command.

| Scope | Git command |
| --- | --- |
| Set the signing key for this repository | `git config --local user.signingKey <fingerprint>` |
| Request the signing key for one commit | `git commit --gpg-sign=<fingerprint>` |

Use the full primary OpenPGP fingerprint in the signing key’s **Fingerprint** column.
An explicit fingerprint must match exactly one stored key. An unknown or
ambiguous fingerprint stops signing.

In **GPG Signing → Automatic Signing**, use **+** to add a verified launcher.
The selected key becomes its automatic signing key. Change the dropdown to move
the launcher to another key, or remove the row to require approval again.
Several launchers can use the same key. Renaming a key preserves its assignments.

A verified running Blessed Script with `gpg-signing: local-write` can sign with the
selected key without a launcher assignment. The grant covers an explicitly
requested fingerprint as well as the assigned or default key.

For ordinary invocations, when Git supplies its usual committer identity, IrnBru signs with the assigned
key for the nearest matching verified launcher. Without an assignment it asks
before using the default key. When Git requests a fingerprint, IrnBru uses that
key. If it differs from the assignment, or the launcher has no assignment,
IrnBru requires approval for the requested key. A matching approval window can supply that approval.

When Git leaves the choice open and more than one signing key is available,
use **Signing key** on the approval card or in the GPG Signing page. The picker
starts on the assigned or default key. Fingerprint suffixes distinguish keys
with the same name. An explicit fingerprint from Git locks the choice.

Changing the selection starts a fresh review of the same payload. It leaves your
launcher assignments and default key unchanged. A timed approval applies only
to the chosen key at its current revision. If the key changes during review,
retry the signing request.

For each signing request, the helper checks the exact payload, its size and
SHA-256 digest, the selected key revision and the calling process. A timed
approval can cover additional commits or tags, including those in other
repositories.

For example, a test runner between ChatGPT and Git can block ChatGPT’s
automatic signing assignment. If you choose **Allow for 5 minutes**, the same
running test runner can start Git again to sign with the approved key in the
same task. IrnBru verifies Git on each request. Restarting the test runner
requires fresh approval. **Allow once** covers just the current request.

The helper keeps the private key and passphrase in its protected Keychain.
It verifies the bundled adapter and signing process and rechecks authority
before returning a signature. A denial or disconnected request yields no
signature. If Git cannot sign, check that the menu bar app is running, the
updated `bru` command is on Git’s PATH, and Git runs as your normal user.
The adapter accepts signing payloads up to 16 MiB.
See the [signing design](../ADR/0020-helper-owned-gpg-signing.md).

## Repeat approvals

Opening an approval window lets the same launcher process sign further payloads with the same selected key. Each request still validates its own payload. Changing the signing configuration closes the window.
