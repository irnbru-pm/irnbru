# Architecture decisions for IrnBru 1.0

IrnBru gives a user on this Mac two points of control: installing code into a protected prefix and authorizing a managed tool to use a credential. The menu bar helper makes the approval decision. Only the installer can install and activate packages in the prefix. These records describe the implemented baseline for the 1.0 discussion.

## Who can authorize an operation?

| Decision | Why it matters |
| --- | --- |
| [0010 · Process ownership and local approval](0010-helper-owned-engine-and-mac-approvals.md) | Closing the app leaves the gates running. Installation authority and private credential custody belong to different processes. |
| [0057 · Configurable approval windows](0057-two-minute-approval-windows.md) | Only a matching live caller and operation can reuse a human approval. |
| [0060 · Internal credential renewal](0060-internal-credential-renewal.md) | Explicit renewal requires review. An authorized command can maintain its existing session. |
| [0053 · Keychain defaults](0053-new-secret-keychain-defaults.md) | Sync and lock-state choices apply when creating secrets. Policies and blessings stay on this Mac. |
| [0021 · Blessed Scripts](0021-local-blessed-scripts.md) | A reviewed script can exercise its declared permissions while the helper can verify the running execution. |

## How does software reach the prefix?

| Decision | Why it matters |
| --- | --- |
| [0033 · Shared package store and installation intent](0033-unified-package-store.md) | The app and CLI use the same protected prefix and installer. The store records which packages the user requested. |
| [0037 · Isotope distribution](0037-reentrant-isotope-release-maintenance.md) | Installation uses a reviewed GitHub asset or a pinned vendor distribution assembled with IrnBru components. |
| [0048 · Approve the resolved bottle plan](0048-approve-resolved-bottles-before-preparation.md) | The user can review the exact dependency graph before the worker downloads or prepares bottles. |
| [0042 · Confined preparation and script exemptions](0042-generic-preparation-and-reviewed-script-exemptions.md) | Core bottle recipes can use supported file operations. Running a script on that path requires an exemption for its exact invocation and bytes. |
| [0055 · Versioned kegs and shared configuration](0055-versioned-homebrew-kegs.md) | The installer retains old contents and preserves local configuration edits. An active dependency link can point a consumer to a newer version. |
| [0058 · Inactive version cleanup](0058-inactive-generation-cleanup.md) | One-time approval covers only the listed inactive versions of installed packages. |
| [0059 · Explicit package inventory](0059-explicit-package-inventory.md) | Validate the size of the explicit package list before committing activation. |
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

The 1.0 installer handles [supported Homebrew formulae](../Packages/package-compatibility.md), [eligible binary casks](../Packages/package-compatibility.md#binary-casks) and reviewed Isotopes. [Third-party tap formulae](../Packages/package-compatibility.md#third-party-formulae) use pinned Ruby recipes and review of prepared files. Managed launchers mediate supported [global npm installs](../Integrations/node.md#global-commands), Go tool installs, [Cargo tools and Rust toolchains](../Integrations/rust.md), and [explicit Python installs with uv](../Integrations/uv.md). [Supported ecosystem entry points](../../README.md#global-installs-with-ecosystem-package-managers)

The v2 issues cover [signed vendor distributions](https://github.com/irnbru-pm/irnbru/issues/43), [Python delegation to uv](https://github.com/irnbru-pm/irnbru/issues/44), [Rust delegation to rustup](https://github.com/irnbru-pm/irnbru/issues/45), and [Node delegation to nvm](https://github.com/irnbru-pm/irnbru/issues/46). Each reviewed Isotope continues to specify its own distribution in 1.0.

Record numbers stay stable for citations. The [historical index](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/ADRs/README.md) indexes archived proposals and decisions.
