# 0020. Sign Git payloads inside the helper’s custody boundary

Git supplies the bytes to sign through the bundled `bru-gpg` adapter. The adapter sends the bounded payload to the menu bar helper over authenticated XPC. The management interface exposes public key metadata. The private key and passphrase stay within the helper and its signed key processor.

Bind each signature to the exact payload, selected key, configuration revision and live requester. The review shows the payload size and SHA-256. An explicit fingerprint selects the signing key. Otherwise the helper resolves the launcher’s assigned key or the default. A verified script can authorize the declared signing operation. Other requests follow launcher policy and the applicable approval rules. A timed window can cover another payload, but every signature still binds its own bytes.

When Git leaves the choice open, the user can select a different enrolled signing key during manual review. The helper retires the old decision ID and Touch ID context, binds the new request and any temporary approval to the selected credential and revision, and retains the payload and caller checks. A key change does not edit launcher policy or the default key.

The helper verifies the key processor before passing private material over its pipe and rechecks authority before releasing the signature. A signature attests to the bytes Git supplied. The user still decides which repository and changes to trust.

[GPG service](../../Sources/IrnBruHelper/GPGService.swift) · [Git setup and key selection](../Integrations/gpg-signing.md)
