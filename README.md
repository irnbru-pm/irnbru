# Automic Vault

A package manager built around security, package integrity, and access control.
It patches supported tools to enforce declared security boundaries and authorize
their operations. It takes an opinionated view of whole developer ecosystems:
runtimes, their package managers, and the tools they install.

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
Installation and execution have separate gate identities, policy records, and UI
controls; neither grants the other's authority. See
[ADR 0007](docs/adr/0007-separate-installation-and-execution-policies.md). The Approval
surface initially consists of ordinary Mac approval windows, with no Touch ID
or iPhone requirement. Enforcement mechanisms remain to be decided.
See [the Approval surface decision](docs/adr/0003-initial-approval-windows.md).

## Execution boundary

Approval permits an execution to proceed; it does not guarantee that the approved
code behaves safely or contain its subsequent behavior. Existing protections
still apply: approval to execute does not grant write authority over immutable
global installations or bypass a separate Authorization Gate.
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
authorized installation changes. Machine-wide execution control follows later;
the first increment does not prevent execution of unmanaged tools.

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
requires resolved-plan authorization, and execution through npm/npx is separately gated.
Cache writes occur only through a controlled path, without giving package code
general cache-write authority. Every execution, including a cache hit, defaults
to fresh Approval; Authorization Policy controls tied to Verified Launchers may
authorize execution automatically. Execution permission does not grant install
or cache-write authority. Execution rules may permit one named package, including
its future versions, or explicitly permit any package for a Verified Launcher.
Package execution rules permit any arguments in the first increment.
Execution of a project-local copy through npm/npx requires an Approval prompt;
matching a protected package's name does not transfer its execution permission.
The first increment adds no project-specific controls or prompt exemptions.
Ordinary project scripts through `npm run`, `npm start`, and `npm test` are outside
the execution gate and run without execution Approval in this increment.
Installation lifecycle scripts remain covered by installation authorization.
An execution rule never authorizes installing an update. Both policies support
Verified Launcher rules. One
approval window may cover a cache installation and its requested execution,
with separate decisions that must both allow it. The exact policy controls and privilege mechanism
remain undecided; a sandboxed setuid helper is a candidate.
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

## Later: execution outside managed installations

The broader ambition is to prevent unvalidated, unverified code from running,
including tools installed into a user's home directory. Machine-wide execution
control is intended future work, not a prerequisite for the first increment or
an implemented guarantee. Investigate Apple's Endpoint Security system-extension
mechanism before choosing an implementation. The admission criteria, scope of
any exception for user-built software, and coverage of interpreted code remain
undecided; they must respect the execution boundary above.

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

Relative to AV v2,3,4 we are not focused on Secrets as much as providing a secure, modern package manager.
