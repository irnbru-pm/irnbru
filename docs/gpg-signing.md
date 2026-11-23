# GPG signing

IrnBru supplies Git with detached OpenPGP signatures for commits and tags.
Open **GPG Signing** in IrnBru, choose a key slot, and generate an Ed25519
signing key with your name and email, or import an armored OpenPGP private key
and its passphrase if encrypted. Choose an empty slot to keep existing keys.
IrnBru exports only public keys. Keep a separate backup of any key you import.

## Sign and verify a commit

Run these commands in the repository you want to configure:

```sh
git config --local gpg.format openpgp
git config --local gpg.program /Applications/IrnBru.app/Contents/MacOS/bru-gpg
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

Use the full primary OpenPGP fingerprint shown for the selected key in IrnBru.
An explicit fingerprint must match exactly one stored key. An unknown or
ambiguous fingerprint stops signing.

Select a key in **GPG Signing** and use **+** under **Execution Control** to add a
verified launcher. The same launcher can appear on several keys. When Git passes
its usual committer identity, IrnBru picks the earliest-created key that lists a
verified launcher in the process chain. If none match, it uses Key 1.

IrnBru then evaluates only that key’s policy. If Key 1 and Key 2 both list
ChatGPT and Key 1 requires approval, IrnBru prompts for Key 1 even if Key 2
allows signing automatically. A denial ends the request. To use Key 2, pass its
fingerprint to Git. Renaming a key preserves its slot and precedence.

Machine authentication settings and task-scoped temporary grants also apply.
The approval binds the exact payload, its size and SHA-256 digest, the selected
key revision and the calling process.

The helper keeps the private key and passphrase in its protected Keychain.
It verifies the bundled adapter and signing process and rechecks authority
before returning a signature. A denial or disconnected request yields no
signature. If Git cannot sign, check that the menu bar app is running, the
adapter path matches the installed bundle, and Git runs as your normal user.
The adapter accepts signing payloads up to 16 MiB.
See the [signing design](adr/0020-helper-owned-gpg-signing.md).
