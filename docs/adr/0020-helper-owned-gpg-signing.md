# 0020: Helper-owned GPG signing

Accepted for stage 6b.

AV5 preserves AV4's Git-compatible GPG Signing Gate, with private-key custody in
AV5's helper rather than returning credentials to the Git adapter. The canonical
[domain language](../../../av/docs/domain-language.md),
[architecture](../../../av/docs/architecture.md), and
[positioning](../../../av/docs/positioning.md) apply.

The bundled, Developer ID signed `av-gpg` accepts Git's signing invocation and
bounded stdin payload. Its XPC peer must be the expected live hardened executable
at the helper's bundled path, with no entitlements. The helper captures original
execution ancestry, arguments, and working directory. The approval displays the
payload size and SHA256, binds the immutable payload, selected credential revision,
configuration generation, gate policy, machine authentication policy, and live
execution. Disconnection or stale authority prevents signature release.

The default and alternate OpenPGP credentials each store their private key,
passphrase, and public key together in one atomic private Keychain value. The
helper's management interface returns only public metadata. Alternate selection
requires an exact configured Verified Launcher requirement in the live ancestry;
a missing alternate credential fails rather than selecting the default. Selection
is separate from authorization. There is one signing gate: Approval Required by
default, Allow Signing for automatic local-write authorization, and explicit Deny.
Existing task-scoped temporary access and per-machine biometric policy apply.

A separate signed, hardened, unentitled child reuses AV4's OpenPGP parser and
signer. Static signature verification precedes spawn; live identity, runtime,
entitlements, original parent, and execution identity are checked before any
private material enters its stdin pipe. Neither private keys nor passphrases
enter arguments, environment, temporary files, logs, or adapter replies. The
helper rechecks authority after signing before returning only the signature.

This is a signing boundary, not a claim that Git's supplied bytes are trustworthy
or that signatures constrain their later use. Non-signing adapter operations
remain ordinary GnuPG operations. AV4 credentials and Git configuration are not
migrated implicitly. Git integration is selected explicitly per repository while
AV4 and AV5 coexist. Generated keys have no private-key export in this increment;
imported originals remain untouched.
