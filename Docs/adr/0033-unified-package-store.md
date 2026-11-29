# 0033. Publish packages through a shared, root-owned prefix

Enabling the elevated helper registers the installer, establishes the protected `/opt/bru` prefix, ensures `/etc/paths.d/bru` names `/opt/bru/bin`, and installs the verified bundled Rust CLI at `/opt/bru/bin/bru`. Onboarding and later setup use the same installation path. Root-owned commands must stay trustworthy even when the caller can write its home directory.

The main app and `bru` request package operations through the menu bar helper. The privileged installer owns protected receipts and public links. Ordinary Homebrew core formulas, including `jq`, use versioned kegs and active `opt` links. Credential-integrated packages use their reviewed artifact identities. Sharing a prefix gives users one command path while preserving the verification each distribution needs.

Refresh discovers candidates without granting approval. Bare `bru upgrade` checks installed packages, including implicit dependencies. It discovers the target set before starting, reviews upgrades in sequence and stops on cancellation or failure. An upgrade reviews the transition from the installed state, including affected dependencies. A later request cannot spend that approval on different bytes or changed installed state. Keep old payloads when switching links. On Homebrew, retained executables may resolve newer active dependencies. Retention alone cannot reproduce the old runtime environment.

[CLI setup](../../Sources/IrnBruInstallation/CLISetup.swift) · [Bottle approval](0048-approve-resolved-bottles-before-preparation.md) · [Keg identity and recovery](0055-versioned-homebrew-kegs.md) · [Isotope distribution](0037-reentrant-isotope-release-maintenance.md)
