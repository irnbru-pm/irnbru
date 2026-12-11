# Architecture decisions for IrnBru 1.0

IrnBru gives a user on this Mac two points of control: installing code into a protected prefix and authorizing a managed tool to use a credential. The menu bar helper makes the approval decision. The installer alone can publish into the prefix. These records describe the implemented baseline for the 1.0 discussion.

## Who can authorize an operation?

| Decision | Why it matters |
| --- | --- |
| [0010 · Process ownership and local approval](0010-helper-owned-engine-and-mac-approvals.md) | Closing the app leaves the gates running. Installation authority and private credential custody belong to different processes. |
| [0057 · Two-minute approval windows](0057-two-minute-approval-windows.md) | Only a matching live caller and operation can reuse a human approval. |
| [0053 · Keychain defaults](0053-new-secret-keychain-defaults.md) | Sync and lock-state choices apply when creating secrets. Policies and blessings stay on this Mac. |
| [0021 · Blessed Scripts](0021-local-blessed-scripts.md) | A reviewed script can exercise its declared permissions while the helper can verify the running execution. |

## How does software reach the prefix?

| Decision | Why it matters |
| --- | --- |
| [0033 · Shared package store and CLI setup](0033-unified-package-store.md) | The app and CLI use the same protected prefix and publisher. |
| [0037 · Isotope distribution](0037-reentrant-isotope-release-maintenance.md) | Installation uses a reviewed GitHub asset or a pinned vendor distribution assembled with IrnBru components. |
| [0048 · Approve the resolved bottle plan](0048-approve-resolved-bottles-before-preparation.md) | The user can review the exact dependency graph before the worker downloads or prepares bottles. |
| [0042 · Confined preparation and script exemptions](0042-generic-preparation-and-reviewed-script-exemptions.md) | Core bottle recipes can use supported file operations. Running a script on that path requires an exemption for its exact invocation and bytes. |
| [0034 · Package-supplied configuration](0034-keg-local-supplied-examples.md) | Upgrades preserve local configuration edits. Variable-data examples stay in the keg. |
| [0055 · Versioned kegs and active dependencies](0055-versioned-homebrew-kegs.md) | The installer retains old contents. A consumer following an active dependency link can see its new version. |
| [0046 · Installation intent](0046-package-installation-intent.md) | A requested package stays visible even when another formula also depends on it. |
| [0043 · Reviewed uninstall](0043-reviewed-package-uninstall.md) | Removal checks active dependents, deletes package files and public links, and preserves credentials. |

## How do credentials reach a tool?

| Decision | Why it matters |
| --- | --- |
| [0049 · File-backed SSH keys](0049-file-backed-ssh-keys.md) and [0050 · SSH client routing](0050-ssh-agent-client-configuration.md) | The encrypted key stays in its file. The agent gates signing, and the user controls whether SSH routes to it. |
| [0020 · GPG signing](0020-helper-owned-gpg-signing.md) | Git receives a signature over its submitted bytes. Key custody stays with the helper. |
| [0052 · Named AWS profiles](0052-aws-named-profiles.md) and [0056 · IAM Identity Center](0056-aws-identity-center.md) | The helper resolves the profile chain and authorizes the credentials delivered to Amazon’s CLI. |

For the other credential-integrated CLIs, the [Isotope inventory](../../Isotopes/README.md) identifies the exact reviewed distribution.

## Boundaries to settle for 1.0

The implemented approval path is local. Cross-device approval would need an enrollment and revocation design.

The 1.0 installer handles [supported Homebrew formulae](../Packages/package-compatibility.md), [eligible binary casks](../Packages/package-compatibility.md#binary-casks) and reviewed Isotopes. [Third-party tap formulae](../Packages/package-compatibility.md#third-party-formulae) use pinned Ruby recipes and staged publication review. Managed launchers mediate supported [global npm installs](../Integrations/node.md#global-commands), Go tool installs, [Cargo tools and Rust toolchains](../Integrations/rust.md). The scope of broader ecosystem mediation, including `uv`, remains open. [Supported ecosystem entry points](../../README.md#global-installs-with-ecosystem-package-managers)

The preference for signed vendor distributions and delegation of requested runtimes to ecosystem managers are planned for [v2](../Planning/irnbru-integration-plan.md#v2-prefer-signed-vendor-packages-and-delegate-to-ecosystems). Each reviewed Isotope continues to specify its own distribution in 1.0.

Record numbers stay stable for citations. The [historical index](../Archive/ADRs/README.md) indexes archived proposals and decisions.
