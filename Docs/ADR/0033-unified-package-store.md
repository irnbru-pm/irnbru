# 0033. Install packages into a shared, root-owned prefix

Enabling the elevated helper registers the installer, establishes the protected `/opt/bru` prefix, ensures `/etc/paths.d/bru` names `/opt/bru/bin`, and installs the verified bundled Rust CLI at `/opt/bru/bin/bru`. Onboarding and later setup use the same installation path. Root-owned commands must stay trustworthy even when the caller can write its home directory.

The main app and `bru` request package operations through the menu bar helper.
The privileged installer owns protected receipts and public links. Installation
places verified files in the shared prefix. Activation makes an installed version
current by updating its managed links under `/opt/bru`.

Ordinary Homebrew core formulas, including `jq`, use versioned kegs and active
`opt` links. Credential-integrated packages use their reviewed artifact
identities. Sharing a prefix gives users one command path while preserving the
verification each distribution needs.

Refresh discovers candidates without granting approval. Install and upgrade review
the transition from the installed state, including affected dependencies. The
approval is bound to that transition and its inputs.

## Installation intent

Record which packages the user requested separately from dependency
relationships. A requested package can also be another package’s dependency.
The installer owns the explicit package set in `/opt/bru/.explicit-packages.json`,
separate from immutable receipts. Install records the requested packages,
upgrade preserves their intent, and uninstall removes it. Journal replay
recovers intent alongside public links after an interruption.

The installer verifies the active protected receipt before marking an installed
package as explicit. A metadata-only change needs no package review. For
variants that can change public command selection, require installation review.
Installation intent grants no credential or execution authority and does not
authorize removal of dependencies.

[CLI setup](../../Sources/IrnBruInstallation/CLISetup.swift) · [Bottle approval](0048-approve-resolved-bottles-before-preparation.md) · [Keg identity and recovery](0055-versioned-homebrew-kegs.md) · [Isotope distribution](0037-reentrant-isotope-release-maintenance.md) · [Package controls](../Packages/package-compatibility.md#package-visibility)
