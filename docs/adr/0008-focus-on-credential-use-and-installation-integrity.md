# Focus on credential use and installation integrity

Status: launch scope superseded by ADR 0009. Credential-use and integrity goals
remain relevant, but protected npm caches and installation-script confinement
are deferred to v6. Supported harnesses will use maintained packages or suitable
existing signed distributions; SHA-based enrollment has been dropped.
See [the current launch scope](0009-av5-launch-scope.md).

The goal is to bring app-style identity and permissions to the command line:
protect developer credentials, let users control their use by verified software,
and preserve the installed tools that enforce those decisions. macOS app
permissions and TCC are the model for the experience, not a claim that av5
implements identical operating-system enforcement.

av5 remains a package manager whose security purpose is protected credential
custody, authorization of supported Secret Use, and managed installations that
ordinary same-user code cannot modify. Owning installation lets av5 deliver and
maintain the tools and runtimes on which those credential boundaries depend.
Use verified vendor-signed distributions where suitable, preserving their
signatures, and minimally patched Isotopes where integration requires them.

Defer arbitrary npm/npx execution control. The execution-policy rules and
project-local execution prompts previously specified in ADRs 0006 and 0007 are
not part of the first increment. Installation authorization, protected global
and cache installations, and installation-script write confinement remain in
scope. A cache miss may require installation authorization; a cache hit does
not require a new general execution decision. Supported Secret Use still passes
through its own Authorization Gate regardless of how the Tool was launched.

The desired future option is to require verified code-signing evidence for the
tools involved in a credential-use chain. Its exact membership, accepted signing
identities, runtime requirements, and coverage of interpreted source remain
unresolved. Signing an interpreter does not authenticate the source or extensions
it loads; a checked box must not claim otherwise. This is an intent to design,
not an implemented guarantee or a requirement to package every tool as an app.

Code signing and protected ownership serve different roles: signature validation
establishes identity and integrity evidence, while installation protection
prevents ordinary modification. A replacement or re-signed artifact cannot gain
credential authority merely by having some valid signature; it must satisfy the
gate's expected identity and integrity requirements. After Secret Application,
the Target still controls the Secret it receives.

General execution control is not required to deliver this purpose. Machine-wide
execution control remains deferred, with no mechanism or delivery commitment in
this increment. Validate concrete credential and installation boundaries before
making guarantees. Shared concepts and claims continue to follow the canonical
[domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md),
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md).
