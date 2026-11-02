# Separate installation authority from credential authority

Status: npm installation policy is a deferred v6 proposal under ADR 0009.
Separation of installation and credential authority remains applicable, as does
the separate opt-in for minor and patch updates to managed Isotopes.
See [the current launch scope](0009-av5-launch-scope.md).

Installation changes and supported Secret Use have separate Authorization Gates,
Authorization Policies, policy records, and UI controls. Reuse the existing
authorization machinery. Installing a package does not authorize it to use
credentials; credential permission does not authorize installation changes.
This separation supports the app-style identity and permission model in
[ADR 0008](0008-focus-on-credential-use-and-installation-integrity.md).

Installation policy covers installing, upgrading, removing, and replacing
packages. Policy evaluation binds the live Verified Launcher and complete
request, including the resolved plan and package inputs. Automatic permission
never grants general filesystem or cache-write authority, bypasses verification,
or relaxes sandbox and publication boundaries. Installation authorization
includes the approved installation scripts.

Installation policy uses a standard gate-wide permission, analogous to the
existing Homebrew gate, without named-package rules. For each Verified Launcher,
automatic installation permission is on or off; off means Approval Required,
not an unconditional denial. The gate has a configurable Default Policy that
starts at Approval Required. Users may explicitly enable automatic installation
in that default, but this broad delegation is discouraged and must be clear in
the UI. As in the existing model, a default allow applies only to eligible
Verified Launchers, never to unverified software.

Use one installation permission for local, global, and managed cache installs
in the first increment. Do not expose separate local/global switches or imply
that project-local package code is safer to execute. Installation destinations
still differ in persistence and replacement scope; each request retains its
exact destination, applicable sandbox write scope, and protected publication
requirements. A unified policy does not merge those enforcement boundaries.

Offer a separate opt-in for automatic updates to av5-managed Isotopes, allowing
users to receive maintained releases without approving every update. This is
distinct from a Verified Launcher's general installation permission and does not
authorize arbitrary package installation or credential use. Each update still
requires an Authorization Decision bound to its resolved plan and verified
inputs, narrowly scoped publication, and preservation of the previous working
installation on failure. The updater's identity and enforcement mechanism remain
to be designed; the opt-in is not general installation write authority.

Enabling automatic updates authorizes future minor and patch updates without
per-update approval prompts. Major upstream upgrades require explicit approval
and must not install automatically under this opt-in. Require biometric
authentication to enable this setting, with the Mac account password as fallback
when biometrics are unavailable. Use system authentication rather than collecting
or storing the password in Automic Vault, matching Mac enrollment. Disabling the
setting requires neither biometrics nor the password. Canceled or failed
authentication must leave automatic updates disabled. This
setting's authentication requirement is separate from the configurable Touch ID
preference for ordinary approval windows.

Checking for available updates requires no approval. Show available major
upgrades on the tool's detail page with the destination version clearly shown.
Choosing Update is the explicit approval to install that displayed version;
do not present a second confirmation. Bind the action to the displayed version
and verified update inputs, rather than silently substituting a newer release.
Discovering a major upgrade must not open an unsolicited approval window.

Settings exposes an on/off default for automatic updates, initially off because
automatic updates are opt-in. Each managed tool can inherit that default or have
an explicit on/off override. Changing the default affects inheriting tools;
explicit overrides remain in effect. Show whether each tool inherits or overrides
the default, consistently with the tool-centric UI.

Newly installed tools inherit the current automatic-update default. Show that
effective setting during installation. Do not create a per-tool override merely
by installing a tool, so subsequent default changes continue to apply.

Enabling the default requires the authentication above, as does a per-tool change
that enables automatic updates. Returning a tool to inheritance requires that
authentication if doing so enables updates. Disabling needs no authentication.
Neither the default nor an override authorizes automatic major upgrades.

Refuse to update a tool while it is running, for both automatic and manual
updates. Leave the installed version intact and explain that the tool must stop
before updating. Do not terminate running processes to perform an update.
Implementation must define reliable detection of use of the managed installation
and prevent a launch racing the update's final check and replacement.
Automatic updates deferred because the tool is running quietly retry after it
stops. Recheck the current automatic-update policy and whether the tool is running
before applying the update; a deferred attempt does not retain permission after
automatic updates are disabled. Major upgrades still require explicit approval.

Supported Secret Use follows its own gate's policy and complete Authorization
Request, using the shared
[domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md)
and [architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md).
No package name, installation status, or installation decision substitutes for
credential authorization.

General npm/npx execution policy is deferred. Cache hits and project-local
execution do not require general execution Approval. A cache miss that requires
installation is subject to installation policy. Earlier proposals for named
package execution rules, continuing trust across versions, and project-local
execution prompts are superseded by ADR 0008 and are not implementation
requirements. Their earlier text remains in version history.

Fresh installation Approval remains the default; an applicable Verified Launcher
policy can authorize the complete operation automatically. Exact UI labels remain
to be decided.
