# IrnBru documentation

[Get started](../README.md#try-it) · [How IrnBru works](how-it-works.md) · [Migrate from Automic Vault](migrating-from-automic-vault.md)

## Permissions

- [Verified Launchers and approval windows](Integrations/verified-launchers.md) · [Shells and other intermediaries](Integrations/intermediaries.md)
- [Blessed Scripts](Integrations/blessed-scripts.md) · [Keyring](Isotopes/keyring.md)
- [SSH agent](Integrations/ssh-agent.md) · [GPG signing](Integrations/gpg-signing.md)

## Hardened tools

[Isotope guides](Isotopes/README.md) · [Migrate credentials](Isotopes/sign-out.md) · [Cloud deployment CLIs](Isotopes/cloud-deployment-isotopes.md)

| | Guides |
| --- | --- |
| Source control | [GitHub](Isotopes/gh.md) |
| Cloud accounts | [AWS](Isotopes/aws.md) · [AWS IAM Identity Center](Isotopes/aws-sso.md) · [Azure and DigitalOcean](Isotopes/azure-and-digitalocean.md) · [Google Cloud](Isotopes/gcloud.md) |
| Hosting | [Cloudflare](Isotopes/cf.md) · [Firebase](Isotopes/firebase.md) · [Fly.io](Isotopes/fly.md) · [Railway](Isotopes/railway.md) · [Vercel](Isotopes/vercel.md) |
| Data and analytics | [Supabase](Isotopes/supabase.md) · [PostHog](Isotopes/hog.md) |

## Packages

- [Compatibility and troubleshooting](Packages/package-compatibility.md) · [Homebrew migration](Packages/package-compatibility.md#migrating-from-homebrew) · [Popular taps](Packages/popular-taps.md)
- [Global installs including Go](how-it-works.md#what-about-global-installs) · [Node and npm](Integrations/node.md) · [Rust and Cargo](Integrations/rust.md) · [uv and Python](Integrations/uv.md) · [mise](Packages/mise.md)

## Development

[Proposal for agent endorsement](Planning/agent-endorsement.md)

- [Build, sign and test](development.md) · [Third-party software](provenance.md) · [License](../LICENSE)
- [Isotope inventory](../Isotopes/README.md) · [Release maintenance](Isotopes/isotope-builder.md) · [Secret store protocol](Isotopes/secret-store-protocol.md)
- [Sidebar icons](Design/sidebar-marks.md) · [Artwork prompts](../Resources/README.md)

### [Architecture decisions](ADR/README.md)

| Area | Records |
| --- | --- |
| Approvals | [App and helper](ADR/0010-helper-owned-engine-and-mac-approvals.md) · [Approval windows](ADR/0057-two-minute-approval-windows.md) · [Blessed Scripts](ADR/0021-local-blessed-scripts.md) |
| Package layout | [Package store](ADR/0033-unified-package-store.md) · [Installation intent](ADR/0046-package-installation-intent.md) · [Versioned kegs](ADR/0055-versioned-homebrew-kegs.md) · [Supplied defaults](ADR/0034-keg-local-supplied-examples.md) |
| Installation | [Bottle review](ADR/0048-approve-resolved-bottles-before-preparation.md) · [Preparation and script exceptions](ADR/0042-generic-preparation-and-reviewed-script-exemptions.md) · [Inventory](ADR/0059-explicit-package-inventory.md) · [Cleanup](ADR/0058-inactive-generation-cleanup.md) · [Uninstall](ADR/0043-reviewed-package-uninstall.md) |
| Credentials | [Keychain defaults](ADR/0053-new-secret-keychain-defaults.md) · [Renewal](ADR/0060-internal-credential-renewal.md) · [AWS profiles](ADR/0052-aws-named-profiles.md) · [IAM Identity Center](ADR/0056-aws-identity-center.md) |
| Git | [SSH keys](ADR/0049-file-backed-ssh-keys.md) · [SSH client routing](ADR/0050-ssh-agent-client-configuration.md) · [GPG signing](ADR/0020-helper-owned-gpg-signing.md) |
| Releases | [Isotope maintenance](ADR/0037-reentrant-isotope-release-maintenance.md) |

For background on the shared security model, see Automic Vault’s
[terminology](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md)
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md).

## Plans and validation

Check [GitHub issues](https://github.com/irnbru-pm/irnbru/issues) for current status.
These records describe specific designs and builds.

- **Package plans** · [Homebrew services](Planning/brew-services.md) · [Rustup](Planning/rustup-toolchains.md) · [uv and Python](Planning/uv-python.md)
- **Credential plans** · [Cloud CLI rollout](Planning/cloud-cli-isotope-plan.md) · [Account migration](Planning/hardened-tool-account-migration.md) · [Authentication approvals](Planning/isotope-auth-approvals.md)
- **Package surveys** · [Binary casks](Packages/binary-cask-validation-2026-12-10.md) · Random taps on [December 5](Packages/random-tap-survey-2026-12-05.md) and [December 6](Packages/random-tap-survey-2026-12-06.md)
- **Automic Vault comparisons** · [Compatibility audit](Planning/automic-vault-parity.md) · [0.3](Planning/isotope-security-0.3.md) · [1.0](Planning/vault-1.0.md) · [RC1](Planning/vault-rc1.md) ([inventory CSV](Planning/vault-inventory-rc1.csv)) · [Process decisions](Planning/vault-process-decisions.md)
- **0.4 and 0.5** · [0.4 validation](Planning/v0.4-validation.md) · [Approval accessibility](Planning/v0.5-approval-accessibility.md) · [Responsiveness](Planning/v0.5-approval-burst.md) ([timings CSV](Planning/v0.5-approval-burst.csv))
- **1.0** · [Privileged installer](Planning/privileged-installer-review.md) · [Accessibility](Planning/v1.0-accessibility.md) · [Tart regression](Planning/v1.0-tart-regression.md) · [RC1 distribution review](Planning/v1.0-release-review.md) · [RC5 release notes](ReleaseNotes/1.0.0-rc.5.md)
- **Isotope checks** · [Sign-out](Planning/sign-out-66.md) · [Railway](Planning/railway-67.md) · [Independent updates](Planning/isotope-updates-68.md)

[Historical archive](https://github.com/irnbru-pm/irnbru/tree/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive) includes older plans, decisions, test reports and the pkgx source review.
