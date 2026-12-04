# Package compatibility

IrnBru installs compatible Homebrew core bottles and binary casks on Apple Silicon with macOS 27
or later. Core installs use JSON metadata. Source builds, unreviewed post-install scripts,
and service management remain outside the installer. Declarative file operations
run inside the unpublished keg; reviewed script exemptions inherit the isolated preparation job’s sandbox. Unknown operations and paths outside the keg fail closed. The first supported third-party formula is HashiCorp Terraform.

## Installing and updating

Run as your normal user, without sudo:

```sh
bru install jq
bru list
bru upgrade jq
bru upgrade  # all outdated installed packages
```

Installation and upgrade resolve a fresh concrete candidate
and its dependencies and request approval in IrnBru. Only after approval does
the isolated job download, extract and prepare the reviewed bottles for publication. An unsupported bottle or dependency can make the whole
candidate fail; being listed by Homebrew does not guarantee compatibility.
Installing a new package can also update installed dependencies. Those old/new
generations and link changes appear in the same review; old payloads are retained.

Packages → Refresh reloads inventory and checks for updates. Select a Homebrew
package and choose Upgrade to review it. An already-current upgrade succeeds
without another approval. Old generations are retained. Use `bru upgrade` to review all outdated packages.

GitHub CLI uses the patched IrnBru Isotope, not Homebrew's gh bottle.
Manage gh and AWS CLI updates on their tool pages; their versions come from the
app's reviewed catalog. Installing an ordinary bottle grants neither credential
access nor general execution authority. See the [Isotope guides](../Isotopes/README.md) for credential integrations. Blessed Scripts carry explicitly
reviewed capabilities. These are not machine-wide execution controls.

## HashiCorp tap

Install the pinned HashiCorp formulae by their qualified names:

```sh
bru install hashicorp/tap/terraform
bru install hashicorp/tap/terraform-ls hashicorp/tap/packer
```

IrnBru evaluates each recipe with the app’s pinned, signed Ruby runtime in a separate read-only
sandbox. The approval identifies the tap revision. The worker verifies each
arm64 release ZIP against the approved checksum and installs its binary.
Terraform and Packer also install Bash, Zsh and Fish completions that reference
their own opt paths. Each formula conflicts with its same-named core formula.
Use the qualified names with `bru upgrade` and `bru uninstall`.
Update discovery follows the revision shipped in IrnBru. Installing from an
arbitrary tap or advancing the snapshot from a moving branch is future work.

## AWS CodeCatalyst runner

`bru install aws/tap/codecatalyst-runner-cli` installs the `ccr` command on
Apple Silicon. The worker evaluates the pinned AWS tap formula, selects the
macOS arm64 release, and checks the downloaded tar.gz against its SHA-256.
The approved archive supplies one executable. Use `ccr --version` to verify it.

## AWS EC2 Instance Selector

`bru install aws/tap/ec2-instance-selector` installs the arm64 command.
The formula, its Ruby ConfigProvider and its per-formula JSON come from the
same AWS tap commit. Ruby loads those files from a private, read-only sandbox
input directory. The worker checks the selected GitHub release archive against
the arm64 checksum from the JSON before publishing `ec2-instance-selector`.
Use `ec2-instance-selector --version` to verify the install offline.

## MongoDB Database Tools

`bru install mongodb/brew/mongodb-database-tools` installs the eight Database Tools
commands on Apple Silicon. IrnBru verifies the vendor ZIP and copies the visible
contents of its release directory. The public commands live in `/opt/bru/bin`.
The README, license, third-party notices and release reports live in
`/opt/bru/opt/tap.mongodb.mongodb-database-tools` alongside `bin`.

## Tart tap

`bru install openai/tools/softnet openai/tools/tart-guest-agent` installs the two
pinned commands on Apple Silicon. The review for Softnet includes its upstream
caveat. Both programs support an offline `--version` check.

On Apple Silicon, `bru install openai/tools/tart` installs the VM runner and its
Softnet dependency. The review lists the three commands that run the verified
Tart executable to generate Bash, Zsh and Fish completions. Each runs in its own
read-only sandbox. The launcher in `/opt/bru/bin/tart` uses the signed app bundle
inside Tart’s keg. Run `tart --version` to check the installation.
[Tart quick start](https://tart.run/quick-start/)

`bru install openai/tools/orchard` installs the Orchard cluster CLI. Its review
lists `orchard completion bash`, `orchard completion zsh`, and `orchard completion fish`.
The signed helper and worker use the same enrollment record for the release
and the same per-shell sandbox as Tart. Run `orchard --version` to verify it.

`bru install openai/tools/tunnel-client` installs the CLI and generates Bash,
Zsh and Fish completions. The bundled `cloudflared` and its manifest live
in the private keg alongside the client. The install review identifies the
upstream service declaration. Service registration and profile configuration
are separate from CLI installation.

## Binary casks

For a CLI such as Codex, use `bru install codex`, `bru upgrade codex`, and
`bru uninstall codex`. On first install IrnBru checks Homebrew core first,
then checks the official cask catalog when the formula is absent. Upgrades
use the source recorded at installation.

A supported cask declares a concrete version, an HTTPS gzip tar archive with
a SHA-256 for the host platform, and one or more `binary` artifacts. The
review lists the public commands. IrnBru keeps the archive layout in the
versioned keg and links only the declared executables into `/opt/bru/bin`.
The review also identifies any skipped shell completion generation or `zap`
cleanup. Removal preserves user data.

Additional install hooks, package dependencies, installer packages and unknown
artifacts make the candidate ineligible. IrnBru checks the declarations again
on every upgrade. A rejected upgrade leaves the installed version active.

## Files and supplied defaults

Homebrew payloads live under `/opt/bru/pkg/<name>/<version_revision>`.
Public commands and `opt/<name>` links select the active version. Keg-only
packages expose only their `opt` link; package-private `libexec` stays in the keg.
The gh/AWS credential integrations and bru bootstrap retain their digest-based stores.

Receipts retain artifact and prepared-content hashes. A different preparation at
an existing version is refused; same-version rebuild replacement is not yet supported.
Ordinary dependency references can follow the active version. Updating a dependency
can affect existing consumers, including running processes. Activation recovers after
interruption but does not switch the whole public namespace atomically.

Bottle configurations live in **`/opt/bru/etc`** across package versions. On upgrade,
IrnBru replaces an untouched default. If you edited the file, IrnBru preserves your
copy and writes the incoming version next to it with the suffix `.default`.
Configuration files are owned by root. Variable-data examples remain in the keg
under `var.example`; runtime variable-data references use `/var`.

Some tools compute paths at
runtime instead of using relocatable references; others need a formula's setup
hook or writable runtime directories. Such packages may install successfully
but need manual configuration or a compatibility fix. Report the formula,
version, command and error, with credentials removed. Do not make the protected
keg writable as a workaround.

## Hooks and runtime configuration

Preparation uses formula JSON through a generic confined file-operation runner.
Unsupported steps abort before publication. Script execution requires a reviewed
exact-content and exact-invocation exemption; the CA bundle script is the first.
It runs as the isolated preparation account within the job sandbox, without user-Keychain access. Scripts inherit the worker’s job-wide writes and download network permissions; exact-code review must account for both. Generated
configuration is published under `/opt/bru/etc`.

For fontconfig, the install review reports that font cache creation is deferred
until first use. To use the bottle's supplied font directories and matching
rules, set `FONTCONFIG_PATH=/opt/bru/etc/fonts` in the
environment of the application using fontconfig. The first font lookup can
then populate the user's cache. Only Homebrew's exact cache-warming recipe
is handled this way.

Relocation preserves the bottle's path conventions: public prefix references
remain public, `opt` references select the active formula, and explicit Cellar
references map to versioned `pkg` paths. Preparation rejects unresolved build-prefix
and staging paths. It does not create hash aliases or infer ownership of public paths.

## When something fails

- **Helper unavailable:** open `/Applications/IrnBru.app`; use Reconnect in
  General if needed.
- **Installer unavailable or out of date:** open Packages and choose
  Enable or Repair Privileged Helper. Approve the background item in System Settings if
  requested, then Refresh.
- **Download/update check failed:** check the connection and Refresh again.
  Discovery alone does not install anything.
- **Approval canceled or connection lost:** refresh inventory before retrying.
  A new attempt requires its own concrete review.
- **Timeout:** refresh inventory first; publication may have completed.
- **Tool running:** quit the tool and retry its update. Old generations remain
  available to processes already using them.
- **Signature, receipt, content or ownership validation failed:** stop and report
  the error. Do not bypass checks, change ownership, or re-sign the installed
  payload.

The package store protects against modification by ordinary user processes.
It does not contain a root/kernel compromise or make installed code trustworthy.
After a supported Target receives a credential, it controls that credential in
its memory. See the shared [security model](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md).

## Installation steps and services

Declarative mkdir, touch, copy/move/remove, write, text replacement, and confined
symlink creation (including source globs) are supported without package-name
allowlisting. Existence and platform guards are supported. General permission
changes, arbitrary execution, service management and writes outside the keg are
not supported. Unknown scripts abort; they are not silently skipped.

IrnBru rejects Container's recipe because its shutdown script has no execution exemption.

See [ADR 0042](../adr/0042-generic-preparation-and-reviewed-script-exemptions.md).

## Uninstall

Use `bru uninstall FORMULA...` (or `bru un`) or select a package and choose
Uninstall in Packages. Approval covers public links, relocation aliases and all installed versions
of each selected package under `/opt/bru/pkg`. Credentials, policies,
dependency installations and user configuration are preserved. Active dependents
must be included explicitly in the same batch; bru itself cannot be removed here.

Observed running tools defer removal. Uninstall does not stop services or run
lifecycle scripts. Reinstall uses the ordinary reviewed installation path.

Package reviews show the selected package’s description and a clickable homepage.
Homebrew descriptions are fetched from the current public formula metadata, including
for uninstall reviews of older installations. They are informational, not evidence
about the installed version or an input to authorization. A failed lookup does not
block the review; homepages open only when clicked.

If a foreground `bru` command cannot reach the package service or privileged
helper, it opens IrnBru with an Enable/Repair Privileged Helper dialog. Setup
requires a separate click and any system approval macOS requires. Retry the CLI
command after setup; IrnBru does not replay it automatically. Background update
checks do not open this dialog. The `irnbru://setup-helper` URL only presents setup
and accepts no command, package, credentials or authorization parameters.

## Check a Homebrew migration

Open a new Terminal window and run `/opt/bru/bin/bru doctor`. It checks helper
registration and connectivity, the installed CLI, and the system path entry.
It prints the paths for a sample of installed commands in a fresh login shell
and a newly launched IrnBru app. Other apps may set their own PATH. Run doctor
inside a Git repository to include its local signing settings.

Doctor reports findings without changing your configuration. Exit status 1 means
a setup or command lookup check failed or could not run. An explicit Git signing
key is advisory because you may have selected it intentionally.
