# Automic Vault

A package manager bringing app-style identity and permissions to the command
line: protected credentials, authorized credential use, and protected tool
installations.
It patches supported tools to enforce declared security boundaries and authorize
their operations. It takes an opinionated view of whole developer ecosystems:
runtimes, their package managers, and the tools they install. Owning installation
supports protected credential custody and authorization of supported Secret Use,
with managed tools protected from ordinary same-user modification. Arbitrary
package execution control is deferred; see
[the scope decision](docs/adr/0008-focus-on-credential-use-and-installation-integrity.md).

Security and access control are the reason to use it. Effortless setup is not
the product thesis.

av5 begins as a separate experiment. Existing Automic Vault users' migration
journeys will be designed later.

av5 owns the tools it installs and manages their full lifecycle. It does not
adopt, wrap, harden, or update installations managed by other package managers.
Its protection and lifecycle guarantees apply to its own installations.

Ecosystem installation is an explicit user action. Installing the av5 app does
not itself install Node/npm.

Retain the Detector subsystem for Secret exposure. Detectors may inspect existing
tool installations and recommend switching to an av5-managed ecosystem when they
find an Exposure. They do not adopt or modify those installations. The ability of
an agent to run `npm install` is not, by itself, a Finding; execution-control gaps
are outside detection's scope. Do not add `sudo` detection or general privilege
and execution-security checks.

Initially, exposed npm credentials are reported without migration; installing
Node/npm does not by itself resolve that Exposure. Credential migration will be
designed and implemented one Tool at a time, in separately reviewable changes
that Max can vet before proceeding to the next Tool. Do not port the existing
migration catalog wholesale. This does not adopt other managers' installations:
migration concerns the Tool's credentials and configuration.

The existing [domain language](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md),
[architecture](https://github.com/automic-vault/automic-vault/blob/main/docs/architecture.md),
and [positioning](https://github.com/automic-vault/automic-vault/blob/main/docs/positioning.md)
are the reference for shared terms and security boundaries. This experiment
explores a package-manager-first product direction; the brief below contains
proposals whose enforcement details remain to be decided.

## Minimal upstream changes

Keep Isotope patches small and preserve upstream behavior wherever the security
boundary permits. Choose the smallest complete design, using existing upstream
and platform mechanisms before adding code. Minimize total maintenance burden,
not just the lines changed in the fork. See
[the decision](docs/adr/0005-minimal-isotope-patches.md).

## Installation invariant

Globally installed tools managed by av5 must be immutable except for explicit
escalation. The managed npm/npx cache is also protected, as specified in
[ADR 0006](docs/adr/0006-protected-npm-cache.md). Project dependencies and other
user-local installations are outside this immutability requirement.
See [the decision](docs/adr/0001-immutable-installations.md).
Escalation authorizes one exact change. Unrelated installations remain protected
throughout, and package-provided code never inherits general installation write
authority. Every installation change requires authorization under installation
policy, which defaults to Approval Required and supports Verified Launcher rules.
Installation authorization remains separate from credential-use authorization;
general npm/npx execution policy is deferred. See
[ADR 0007](docs/adr/0007-separate-installation-and-execution-policies.md). The Approval
surface initially consists of ordinary Mac approval windows, with no Touch ID
or iPhone requirement. Enforcement mechanisms remain to be decided.
See [the Approval surface decision](docs/adr/0003-initial-approval-windows.md).

## Execution boundary

Authorization permits a supported operation; it does not guarantee that the
participating code behaves safely or contain its subsequent behavior. After
Secret Application, the Target controls the Secret it receives. Credential use
does not grant installation write authority or bypass another Authorization Gate.
See [the decision](docs/adr/0002-execution-approval-limits.md).

Installation scripts are a narrower exception: run them under a macOS system
sandbox profile to restrict their installation-time authority. Permit broad
filesystem reads for compatibility, subject to existing OS permissions, while
confining filesystem writes to the approved package workspace for global installs
or the approved project directory for local installs. Local scripts may write
project files outside `node_modules`. The profile adds
no sensitive-file read exclusions or network restrictions in this increment. The profile,
execution account, and supported macOS versions still require validation. See
[the sandbox decision](docs/adr/0004-sandbox-installation-scripts.md).

## First increment

Start with Node/npm to prove immutable global installations and narrowly
authorized installation changes, establishing the installation foundation for
protected credential use. General execution control is deferred; the first
increment does not prevent execution of unmanaged tools.

The first increment does not include the existing Homebrew gate.

The first increment includes global package installation, upgrade, and uninstall.
Each requires installation authorization. A failed upgrade must preserve the previous
working installation.

Abort a global installation if it would replace a command exposed by another
installed package. Identify the conflict and preserve the existing command;
the conflicting package must be explicitly removed before replacement.

Deliver Node/npm as an Isotope and keep it updated through the existing Isotope
maintenance process. av5 manages one active Node version; Isotope updates replace
it. Side-by-side runtime versions and per-project version selection are outside
the product's scope. Installing an updated Isotope remains subject to the global
installation authorization boundary.

Offer a separate opt-in for automatic updates to managed Isotopes. Each update
retains the same integrity checks and scoped installation authorization; enabling
updates does not grant general package-installation or credential permission.

Both project-local `npm install` and global `npm install -g` require installation
authorization, defaulting to Approval Required. Installation policy uses one
gate-wide automatic permission per Verified Launcher for local, global, and
managed cache installs, without named-package rules or separate local/global
switches. Its configurable default starts at Approval Required;
enabling automatic installation by default is an explicit, discouraged broad
delegation, applicable only to eligible Verified Launchers.
Project dependencies remain user-writable. Approval for a local install does not
make them immutable or contain the
approved operation's subsequent behavior.

npm/npx uses a protected av5-owned cache under `/opt/av`. Cache installation
requires resolved-plan authorization. Cache writes occur only through a controlled
path, without giving package code general cache-write authority. General execution
Approval for cached packages, project-local packages, and ordinary project scripts
is outside this increment. Supported Secret Use still requires authorization at
its own gate. Installation lifecycle scripts remain covered by installation
authorization and the installation-script sandbox. The privilege mechanism
remains undecided; a sandboxed setuid helper is a candidate.
See [the cache decision](docs/adr/0006-protected-npm-cache.md).

Installation authorization covers a resolved plan identifying the selected package versions,
dependencies, destination, and exact package inputs. A changed plan or substituted
package input requires a new Authorization Decision. The same authorization
covers files generated or downloaded by those inputs' installation scripts for
publication within the approved installation destination; those output bytes
need not be known before authorization.

Before authorization, av5 may download package metadata and artifacts into staging.
It must not execute package-provided code or change project files or protected
installations during that preparation.

The first increment supports the public npm registry. Private registries and
their credential handling are deferred to a later increment using the existing
Secret model.

Global npm installation accepts arbitrary packages from that registry, subject
to authorization and protected installation; it is not restricted to an Automic
Vault-curated catalog.
Installing a package does not make it an Isotope or imply that Automic Vault has
reviewed its behavior. Package compatibility still requires validation.

One installation authorization explicitly includes running package-provided installation
scripts; those scripts do not require a separate Approval. Scripts receive no
authority to modify protected installations. Publishing a global installation
is a separate, narrowly privileged step within the approved operation.

## Deferred execution control

General npm/npx execution approval and machine-wide execution control are outside
this increment. They are not prerequisites for protected credential custody,
authorized Secret Use, or installation integrity. Their mechanism and scope
remain undecided; see [the scope decision](docs/adr/0008-focus-on-credential-use-and-installation-integrity.md).

# Brief

We are an app. Setup requires adding /opt/av/bin to the /etc PATH. We install ecosystems to /Library/Ecosystem per macOS conventions but add stubs to /opt/av/bin or /usr/local/bin if you prefer so things work.

- Start with only a few packages:
  - Node (vendored)
  - npm
    - isotope
    - `npm i` has an Authorization Gate defaulting to Approval Required, with Verified Launcher rules
    - `npm i -g` has an Installation Gate
      - global installs are immutable via automic:vault user & group
      - `/Library/Node` is the destination
  - Pythons only provided via `uv`
    - we install small shims,
    - `uv` is vendored but ideally we install Python Foundation codesigned Pythons (so it may not be possible to use vendored `uv` :/)
    - Pythons install to /Library/Python/
  - Rust/Cargo via `rustup`
    - we do some fancy engineering to provide shims so you don’t need to source its .env)
    - `crate install` defaults to immutable storage in `/Library/Rust/` using Installation Gate
  - `gh`
    - same as the current Automic Vault `gh`
  - `aws`
    - same as the current Automic Vault `aws`

The package-manager approach supports secure credential use by owning the tools
and runtimes that participate in it. A future option to require verified signing
throughout a credential-use chain is a design goal; its exact scope, including
interpreted source, remains unresolved. Prefer verified vendor signatures where
suitable and minimal Isotope patches where needed.
