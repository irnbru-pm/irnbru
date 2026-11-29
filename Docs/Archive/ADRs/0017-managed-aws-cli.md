# Managed vendor AWS CLI

Stage five uses the complete Amazon-signed AWS CLI distribution, pinned to a
reviewed package digest. Build preparation checks the installer identity,
notarization, version and every native component without running installer
scripts. The privileged installer publishes only files listed in its compiled-in
manifest, hashes every copied resource, validates native signatures, and protects
files and directories before activating the generation. Update identity binds
both the vendor manifest and AV launcher digest, so a launcher-only fix remains
an explicit candidate even when the vendor version is unchanged. A separate
operation lock spans checking that composite identity and both publications. It retains old generations
under ADR 0016. It never changes AV4 or another installation.

A small signed, protected AV5 launcher starts the vendor executable with an empty
home, sanitized environment, disabled ambient credential providers, and an unlinked
configuration descriptor. Its registration contains the live launcher's exact
arguments, the protected vendor generation and a bounded profile snapshot. The
launcher stays alive while AWS runs. The credential helper must be an immediate
child of that exact vendor process, whose original parent must be the registered
launcher. All links, arguments and live identities are revalidated. The AV launcher
is transport and cannot become a Verified Launcher granting authority to itself.
This replaces AV4's launcher-to-vendor exec transition with a live parent binding.

Credential custody, STS issuance and MFA remain in the menu helper. Credentials
are never delivered to the launcher parent. AWS has its own gate and default key
pair, while sharing approval windows, timed controls and the machine's Touch ID
preference. Existing AWS credentials are not imported automatically. Default,
region, MFA and default-rooted role chains retain AV4's narrow profile model.
No credential_process, SSO, web identity or independent named keys are accepted.

Port the shipped read allowlist without broadening it for new vendor operations.
IAM and applicable STS requests retain elevated classification even when a role
or MFA may avoid long-lived keys. Explicit credential export is Secret Disclosure.
Authorization must still bind the exact request, live process, credential revision
and gate revision across asynchronous STS issuance. No caching across invocations
or credential persistence outside the private Keychain is permitted.
