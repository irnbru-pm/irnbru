# Package compatibility

IrnBru installs compatible Homebrew core bottles and binary casks on Apple Silicon with macOS 27
or later. Core installs use JSON metadata. Source builds, unreviewed post-install scripts,
and service management remain outside the installer. Declarative file operations
run inside the unpublished keg; reviewed script exemptions inherit the isolated preparation job’s sandbox. Unknown operations and paths outside the keg fail closed. The first supported third-party formula is HashiCorp Terraform.

On Apple Silicon, IrnBru selects the macOS 27 bottle (`arm64_golden_gate`)
or a universal bottle (`all`). Older macOS bottles are ineligible.

## Installing and updating

Run as your normal user, without sudo:

```sh
bru install jq
bru list
bru upgrade jq
bru upgrade  # all installed packages eligible for bulk upgrade
```

Installation and upgrade resolve a fresh concrete candidate
and its dependencies and request approval in IrnBru. Only after approval does
the isolated job download, extract and prepare the reviewed bottles for installation.

A single `bru install` can include core packages, hardened tools and tap
formulae. IrnBru reviews them together. If a package fails, IrnBru skips
packages that need it and continues with independent packages. If two packages
claim the same command, the review can exclude both. Existing files stay in
place. New downloads or commands outside the initial approval require review.
A canceled request or a change to the approved installation state stops the
operation.
Installing a new package can also update installed dependencies. Those old/new
generations and link changes appear in the same review; old payloads are retained.

Packages → Refresh reloads inventory and checks for updates. Select a Homebrew
package and choose Upgrade to review it. An already-current upgrade succeeds
without another approval. Old generations are retained. Use `bru upgrade` to review eligible updates for installed packages and managed tools. Bulk upgrades honor the major-upgrade deferral setting.

`bru outdated` shows the menu helper’s cached Homebrew and [Isotope](../../Isotopes/README.md)
updates. The helper checks Homebrew hourly. The first request waits for results
if the cache is empty. Older results show the last check time while the helper
refreshes in the background. Run `bru outdated --refresh` to wait for a fresh
check. `bru upgrade` always prepares a fresh plan.

A higher `+bru.N` revision can fix a tool without changing its upstream
version. Run `bru upgrade doctl` to review a compatible signed release
independently of the app. AWS uses the bundled launcher and the vendor release
from the signed catalog. If a check fails, retry before assuming the tool is current.

Run `bru cleanup` to review old versions of installed Homebrew formulae,
binary casks and AWS CLI revisions. Limit the review with `bru cleanup jq tree`
or `bru cleanup awscli`. Approval deletes
the listed directories for all users. IrnBru skips versions protected by
package references, public links or detected running executables. Stop programs
using old versions first, since scripts and loaded libraries can escape detection.
[Cleanup and recovery](../ADR/0058-inactive-generation-cleanup.md)

Bare `bru upgrade` checks installed packages, including dependencies and managed
tools, before starting upgrades. If some checks fail, it processes eligible
updates it found and reports the incomplete checks.

The Packages window and `bru upgrade` review multiple targets together. If a
package fails preparation, IrnBru skips it and the targets that depend on it.
Independent upgrades can still finish. The results show how many packages
changed and why others were skipped. The CLI returns a nonzero status for a
partial result. Cancellation, lost contact with the installer or a changed
inventory stops the request.

Running replacements still require approval. By default, a CLI batch skips
them and their dependents. Use `bru upgrade --allow-running` to include them.
Restart those programs after the upgrade to use the new versions.

GitHub CLI uses the patched IrnBru Isotope, not Homebrew's gh bottle.
Manage gh and AWS CLI updates on their tool pages; their versions come from the
app's reviewed catalog. Installing an ordinary bottle grants neither credential
access nor general execution authority. See the [Isotope guides](../Isotopes/README.md) for credential integrations. Blessed Scripts carry explicitly
reviewed capabilities. These are not machine-wide execution controls.

## Package visibility

The Packages view normally shows explicitly installed packages and Isotopes.
It also shows dependencies with eligible updates. Turn off **Hide Dependencies**
to show the full inventory, including deferred major upgrades.

Choose **Keep Listed** in a dependency’s context menu to mark it as explicit.
You can also request installation of an already installed package to keep it
listed. For variants that can change public commands, **Keep Listed…** opens a
review of the command changes.

With no selection, **Upgrade** includes all eligible updates, including
dependencies. With a selection, it upgrades only the selected outdated
packages. You can explicitly select a deferred major upgrade after showing the
full inventory. The badge counts the upgrades the button will request.

## Homebrew core post-install audit

IrnBru checks post-install recipes for core bottles and their runtime dependencies
during preflight. If a recipe requires an unsupported operation, direct installs
and upgrades that resolve that formula stop before downloading or installing a
keg. An already installed generation stays available.

The December 9, 2026 audit examined the [Homebrew core formula index](https://formulae.brew.sh/api/formula.json)
at catalog revision [116469397122](https://github.com/Homebrew/homebrew-core/tree/116469397122f5840805627cc091d76c93744dff).
Run the check to get the current formula list, exact rejected recipes and reason,
and reverse dependency list for each rejection. The report also records hooks on
disabled formulae and on formulae without an eligible bottle.

```sh
cargo build --locked --bin bru-prepare
Build/Cargo/debug/bru-prepare --check-core-post-install
```

Run the checker from the repository root. It reads the checkout’s
`Native/bru/preparation/core-post-install/pins.json` so you can test a proposed
change before merging. The optional argument is a saved Homebrew `formula.json` index. The checker uses
live preflight rules against that index, and fetches a changed bottle when it needs
to inspect a pinned script. The GitHub workflow runs daily, attaches the JSON
report, and fails for a newly rejected recipe, a missing review pin or a
change to a reviewed pin. It downloads and inspects script bytes without
executing them.

The `missing_pins` section lists each eligible formula by its exact name,
including versioned variants, with the selected bottle target and reason.
It covers recipes that IrnBru rewrites or skips, compiler configuration,
reviewed script exemptions and package-specific bottle repairs. Unchanged
generic file operations need no special review. When adding a repair that
runs without an upstream hook, include the formula in
[`custom_staging`](../../Native/bru/src/catalog/core_post_install.rs).
Review each finding before adding a pin. The audit never updates pins.

### Reviewed setup and manual steps

The daily workflow also compares the formula sandbox’s portable Ruby version,
macOS arm64 bottle tag and SHA-256 against Homebrew/brew. This is separate
from the installable `ruby` formula, whose revision, source checksum, recipe
and bottle are tracked in the signed core catalog.

IrnBru matches the [complete reviewed recipes](../../Native/bru/preparation/core-post-install/recipes.json)
before substituting the actions below. A changed recipe needs review. Read
the setup instructions in the install review, including those for dependencies.
Installation alone does not initialize mutable service or user data.

| Formula | Setup |
| --- | --- |
| `mono`, `neovide` | Their hooks apply only to Linux. |
| `container` | Stop the service before upgrading. The launchers use the keg’s plugins. Restart the service and configure a kernel before use. Shared third-party plugin directories are not created. |
| `macvim`, `morpheus` | The worker re-signs and verifies the relocated application bundle. |
| `emscripten` | The worker stages the compiler configuration. Set `EM_CACHE` to a writable directory. |
| `ghc`, `ghc@9.10`, `ghc@9.12` | Run the supplied `libexec/bru-package-db` helper as your user and set `GHC_PACKAGE_PATH` to its output before using the compiler. Rebuild the cache after upgrading. |
| `minimal-racket` | The installer checks the declared OpenSSL library links. Use `raco setup --user` for user collections. |
| `janet` | Bootstrap JPM from a writable copy of its sources into your own prefix. |
| `bareos-client`, `cfengine` | Configure the service and its private working directories as the service owner. |
| `rpm`, `cracklib`, `abricate` | The database owner must initialize writable data separately. |
| `jnethack`, `nethack` | Provision a private player directory under `/var/games` and create the save and score files shown in the review. |
| `dsda-doom` | Supply a WAD with `-iwad`. |
| `tzdb` | The installer leaves the system time zone alone. |

Sapling and Sugarjar use the managed GitHub CLI. Iamy and rosa-cli use
the managed AWS CLI. The helper includes missing tools in the install review. A universal bottle can still require
Linux, as `abi-dumper` and `wayland-protocols` do.

### Nagios and wemux accounts

- For Nagios, choose the service account and group, then set `nagios_user`
  and `nagios_group` in `/etc/nagios/nagios.cfg`. Give that account
  write access to the configured state and log directories before starting the
  service. [Nagios main configuration](https://assets.nagios.com/downloads/nagioscore/docs/nagioscore/4/en/configmain.html)
- For wemux, list the accounts allowed to host sessions in `host_list` in
  `/etc/wemux.conf` before starting a server. [wemux configuration](https://github.com/zolrath/wemux/blob/master/wemux.conf.example)

### Vendor releases

`bru upgrade mise`, `bru upgrade uv` and `bru upgrade awscli` follow the
[vendor pins](../../Native/bru/preparation/core-post-install/vendors.json) in the signed catalog.
The helper and privileged installer authenticate the same snapshot. The
installer checks the archive identity and the files being published.
Installed generations keep their own receipts when the catalog advances.

On the signing Mac, [install the catalog signer](#catalog-signer) first.
Run the following from the checkout with Python 3, Minisign and Xcode available.

```sh
Scripts/update-vendors --check
Scripts/update-vendors
Scripts/sign-core-catalog --check
```

The first command reports stable releases without changing files. The second
verifies the existing signed inputs and downloads changed releases. It checks
the GitHub asset digests and Developer ID signatures for mise, uv and uvx,
plus the signed mise checksums. For AWS it verifies Amazon’s notarized
installer, package version and native payload before building the file
manifest. It never runs a vendor installer. A failed verification stops the
update. The updater also renews a valid catalog in its final week.
An expired catalog requires manual review and `Scripts/sign-core-catalog`.

Commit `vendors.json`, `pins.cms` and any changed `Isotopes/aws/manifest.json`
together. Publishing that commit on `main` makes the releases available on
the helper’s next catalog refresh. Changes to allowed file layouts, launcher
code or credential policies still require an app release.

### Catalog signer

`Scripts/sign-core-catalog --check` works offline without the installed
signer or a private key. Signing and vendor updates use a separate hardened
Swift executable. To install it, review `Scripts/install-catalog-signer`,
`Scripts/internal/CatalogSigner.swift`, `Sources/CProcessInfo/CProcessInfo.c`,
`ca_catalog.py`, `catalog_inputs.py`
and `Sources/IrnBruCore/ReviewedCatalog.swift`, then run

```sh
Scripts/install-catalog-signer
```

The installer binds the signer to this checkout and signs it with the
Developer ID Application identity. It embeds the input checks in the executable.
The signer runs those checks with isolated system Python, validates the
catalog fields, sets the issue time and 30-day lifetime, and uses Apple's
CMS encoder directly. It accepts no caller-supplied message, file, or key.
Reinstall explicitly after reviewing changes to the signer or its embedded
checks, moving the checkout, or replacing the signing certificate.

When Keychain prompts, **Always Allow** is optional. Check the requester
is `IrnBruCatalogSigner` at
`~/Library/Application Support/IrnBru/CatalogSigner/IrnBruCatalogSigner`
with identifier `dev.mxcl.irnbru.catalog-signer` and team `ZU76A67LGU`.
The catalog command needs no permanent grant for `/usr/bin/security`.

With a valid previous catalog, the signer skips **Sign Catalog** for
descendants of the OpenAI-signed `/Applications/ChatGPT.app`. It checks
the original parent chain in the same user and audit session before and
after verifying the live app's Developer ID signature. Run the installed
signer with `--validate` from this checkout to check recognition without signing.

This covers interactive ChatGPT sessions as well as scheduled jobs. Any
descendant can request signing of the validated checkout contents. The
launcher check cannot establish who edited those files or whether upstream
published them. Review the source diff and verify artifacts before signing.

Other callers still get a review for changes and early renewals. A valid,
unchanged catalog can renew unattended in its final week for any caller.
Expired catalogs always require review. The command verifies the signature
and compares the signed contents with the source files before replacing `pins.cms`.

### Reviewed release pins

To publish a reviewed version or bottle change, edit
[pins.json](../../Native/bru/preparation/core-post-install/pins.json) and run
the audit above from the repository root. Keep one field per line and only
the selected bottle. Omit Linux variants, empty optional lists, empty
`variations`, null fields and false `keg_only` and `post_install_defined` flags.
Keep `dependencies` even when empty. The audit ignores Linux variants and
compares omitted fields using their defaults. Review the changes before signing.

```sh
Scripts/sign-core-catalog
Scripts/sign-core-catalog --check
```

Commit both `pins.json` and `pins.cms`. Merging to `main` publishes the signed
catalog independently of the app. Signing uses the Developer ID Application
identity in Keychain. The signature covers the exact payload, format identifier,
issue time and a 30-day expiry. The daily workflow verifies the signature and
compares the contents against the source. It fails with a week left to renew.
Re-sign before expiry even if the pins have not changed. Changes to preparation
code still need an app release.
[Isotope releases](../../Isotopes/README.md) are separate.

The menu helper downloads [pins.cms](../../Native/bru/preparation/core-post-install/pins.cms)
from GitHub on launch and about every six hours. Concurrent requests share
one refresh. After a failure, automatic checks wait five minutes. A user
request retries immediately.

The helper keeps one signed catalog in the user’s Caches directory. If the
network or server is unavailable after a restart, the helper checks the
cached file’s signature, validity window and exact match with the saved
Keychain revision before using it. Expiry applies even during an outage.
If the cache is missing, damaged or expired, reconnect to refresh it.
This lets IrnBru read reviewed pins offline. Downloads still need a connection.

Before using a new catalog, the helper saves its issue time and the SHA-256
digest of the signed payload in its private, device-local Keychain group.
It rejects older catalogs and different payloads with the same issue time,
including after a restart. A new signature over identical content is fine.
If the helper cannot read or save the required revision, it cannot use that
snapshot. The record is per macOS user. First use on a new account or after
a Keychain reset establishes a new baseline from a valid signed catalog.

The CLI requests package plans over XPC. The helper supplies the signed bytes
to its read-only planner and, through the installer, to the isolated preparation
worker. Each process verifies the signature and signer before using any pin.
Each job uses one snapshot throughout. The CLI never supplies a catalog.

For pinned packages, direct installation, upgrade discovery and dependency
resolution use the reviewed formula snapshot and bottle digest. The snapshot records Homebrew's
catalog revision, the formula's source checksum, the exact invocation recipe
and the Apple Silicon bottle selected during review. The daily check reports
the old and new source checksum, recipe, bottle or script digest when those
inputs change. For changed text scripts, it includes the contents when the
reviewed and upstream bottles are available. A maintainer reviews the upstream formula and any bundled
scripts and repeats the relevant staging and runtime checks before advancing
the pin. Adding a pin requires committing the reviewed metadata and the SHA-256
of any bundled post-install script the handling depends on.

### Reviewing a new ca-certificates script

Keep the previous pin until the new bottle and its `libexec/post-install`
script pass review. The script inherits the preparation job’s network access
and can write throughout that job. Review the full script and test the generated
trust bundle. A change to the invocation, arguments or allowed executables
requires a new worker. A change to the script alone can ship in the signed catalog.

Before the first script change, save the last compatible pin while it is still
in `pins.json` and commit the resulting file alongside the updated catalog.

```sh
cd Native/bru/preparation/core-post-install
jq '.["ca-certificates"]' pins.json > legacy-ca-certificates.json
```

Update the CA pin in `pins.json`, including the reviewed SHA-256 under
`irnbru_reviewed_scripts["libexec/post-install"]`. From the repo root, run
`Scripts/sign-core-catalog`. Before signing, it downloads each required CA
bottle and verifies the bottle and script digests against the reviewed records.
The offline `--check` verifies the signed records against the checkout.

Older workers read the compatible pin in `pins`. Updated workers prefer the
complete `caCertificates` record when present. Both receive the same updates
for other packages. Refreshing the catalog does not replace an installed trust
bundle. That happens during package installation or upgrade.

## Third-party formulae

Install a qualified formula with `bru install owner/tap/name`. IrnBru resolves one tap revision and runs its Homebrew formula in sandboxed Ruby. Sibling Ruby and data files come from that revision. Runtime dependencies go through the same review as the requested package. The helper reviews the staged commands and their destinations before installation.

**Publisher unverified** means the tap supplied both the download URL and the
checksum or Git commit. IrnBru checks that the download matches the recipe.
That check alone cannot identify the publisher. These installs and upgrades
require explicit approval even on YOLO. The Verification tab lists affected
packages, including dependencies. The CLI also prints the warning.

A Ruby `post_install` is optional. The install review shows the method from the pinned formula next to an unchecked box for that package. Selecting it runs the method in the unprivileged staging sandbox before the helper reviews the resulting files for installation. A hook that needs network access, writes to the live prefix, or tries to launch an unavailable program can still fail. The selection applies only to this installation. Upstream-disabled formulae report Homebrew’s disable reason.

The download worker verifies the source checksum before unpacking. Gzip, XZ, bzip2, Zstandard, and plain tar payloads use the same tar member checks. Other file containers supported by the system archive reader, including 7-Zip, XAR and cpio, are materialized as bounded regular files and directories. Disk images requiring a mount and legacy formats requiring an external unpacker remain unsupported.

Before preparation, bru shows the pinned formula source, declared inputs and private build tool bottles. A short metadata probe can also supply the primary download size and redirect destinations. When a supported build tool discovers more inputs, the worker asks for approval before fetching them. A redirect to a new host also requires approval unless the initial review already covered that destination for the same input and pin. Ruby and build subprocesses stay offline.

Git sources may use a public smart HTTPS server and a full commit ID. The worker verifies the commit, its trees and blobs, including the filenames, link targets and executable bits. The installation receipt records the commit and the SHA-256 of the resulting source archive. Tag-only Git sources lack a verifiable pin.

A source build that declares Xcode as a build requirement checks the selected Xcode version. A compatible bottle skips that build-only requirement. For Xcode builds from pinned Git sources, the worker can prepare read-only local mirrors for versioned dependencies with full Git pins in `Package.resolved`. SwiftPM then builds offline with the selected Xcode.

When a formula declares core `node` and uses Homebrew’s standard npm install helper, the builder runs npm from the selected Node keg. It loads Node’s libraries from the dependency versions selected in the same transaction, including already-installed versions the installer approved for reuse. npm lifecycle scripts are disabled, and registry downloads go through the download worker.

A tap formula can invoke its declared, versioned Python directly to create a virtual environment. The source build worker runs those commands offline. Calling Homebrew’s virtualenv installation helper starts a separate offline wheel builder with the formula’s selected Python, its checksummed resources and IrnBru’s pinned build tools. Including the Ruby mixin alone does not start a Python build.


For tap source builds, plain `:build` dependencies and their runtime dependencies come from verified core bottles. Build commands run offline with read-only access to those tools. Tap source builds that invoke Apple compilers require the standalone Command Line Tools (install with `xcode-select --install`). The build worker sets `DEVELOPER_DIR` to `/Library/Developer/CommandLineTools` for its subprocesses. The job discards build-only kegs after staging. A dependency also needed at runtime is installed once. Go builds use vendored modules or a private file proxy populated from the verified source archive’s `go.sum`. The download worker checks module hashes and includes those downloads and the build tool bottles in the installation review. Pouring a tap bottle skips build-only dependencies.

Homebrew can generate shell completions with an executable from the source build. After a successful build, bru matches the installed executable’s digest to a native binary in the build output and copies it into the offline completion runner. Each shell receives the arguments specified by Homebrew and the formula.

For example, `bru install aws/tap/ec2-instance-selector` reads the formula and its architecture-specific checksums from the same tap tree. `bru install openai/tools/tart` stages Softnet, the Tart app bundle, the command launcher and shell completions. Private files live under the package’s qualified opt directory.

See [third-party tap compatibility](popular-taps.md) for the replayable cohort.

## Binary casks

For a CLI such as Codex, use `bru install codex`, `bru upgrade codex`, and
`bru uninstall codex`. On first install IrnBru checks Homebrew core first,
then checks the official cask catalog when the formula is absent. Upgrades
use the source recorded at installation.

For a qualified tap name, IrnBru checks the formula locations and then the tap’s `Casks` directory at the same commit. Versioned names such as `tool@12` and `tool@3.12` use the same lookup. Tap casks are evaluated by the sandboxed Homebrew runtime and checked against the binary-cask artifact rules.

A supported cask declares a concrete version, an HTTPS download with a
SHA-256 for the host platform, and one or more `binary` artifacts. IrnBru
accepts gzip tar archives. Official casks can also supply a single extensionless
executable whose filename matches the declared source. For example,
`bru install claude-code` publishes `claude` and checks for a conflict with
`claude-code@latest`.

The review lists the public commands. IrnBru keeps the archive layout in the
versioned keg and links only the declared executables into `/opt/bru/bin`.
The review also identifies any skipped shell completion generation or `zap`
cleanup. Removal preserves user data.

Additional install hooks, package dependencies, installer packages and unknown
artifacts make the candidate ineligible. IrnBru checks the declarations again
on every upgrade. A rejected upgrade leaves the installed version active.

## Files and supplied defaults

Installed packages use version directories under `/opt/bru/pkg/<name>`.
Homebrew includes the formula revision in its version, and IrnBru releases include
their integration revision. Rebuilt `ca-certificates` bottles, npm, Go, Cargo, Rust toolchains, and managed tools
that ship different contents under the same version get a separate directory
with an install revision such as `1.100.1_2`. This layout also applies to
gcloud. The `bru` command itself is installed in `/opt/bru/bin`.

Public commands and `opt/<name>` links select the active version. Keg-only
formulae normally expose only their `opt` link. Reviewed exceptions include
versioned PostgreSQL exports and the Python 3.10 and 3.11 bootstrap commands.
Package-private `libexec` stays in the keg.
Receipts retain artifact and prepared-content hashes. A Homebrew rebuild with
different contents at an existing version is refused.
Ordinary dependency references can follow the active version. Updating a dependency
can affect existing consumers, including running processes. Activation recovers after
interruption but does not switch the whole public namespace atomically.

IrnBru rewrites Homebrew configuration paths to **`/etc`** at runtime.
Installation leaves `/etc` alone. Use the templates in **`/opt/bru/etc`** to
set up any system configuration you need. For example, compare
`/opt/bru/etc/my.cnf` with `/etc/my.cnf` before adopting MySQL defaults.

OpenSSL 3 and 4 use their configuration directories under `/opt/bru/etc` so
their default `cert.pem` links resolve to Bru’s managed CA bundle.

Templates persist across package versions. On upgrade,
IrnBru replaces an untouched default. If you edited the file, IrnBru preserves your
copy and writes the incoming version next to it with the suffix `.default`.
Templates are owned by root. Variable-data examples remain in the keg
under `var.example`. For an active formula, find them at
`/opt/bru/opt/<package>/var.example`. Ordinary runtime variable-data references use `/var`.
IrnBru keeps the D-Bus machine ID at `/opt/bru/etc/dbus-1/machine-id`.

Some tools compute paths at
runtime instead of using relocatable references; others need a formula's setup
hook or writable runtime directories. Such packages may install successfully
but need manual configuration or a compatibility fix. Report the formula,
version, command and error, with credentials removed. Do not make the protected
keg writable as a workaround.

## Hooks and runtime configuration

Preparation uses formula JSON through a generic confined file-operation runner.
Unsupported steps abort before installation. Script execution requires a reviewed
exact-content and exact-invocation exemption; the CA bundle script is the first.
It runs as the isolated preparation account within the job sandbox, without user-Keychain access. Scripts inherit the worker’s job-wide writes and download network permissions; exact-code review must account for both. Generated
configuration templates are installed under `/opt/bru/etc`.

For GnuPG, the review explains how to restart your own agent after an upgrade. For PostgreSQL, the review gives an `initdb` command for creating a new cluster as its intended owner in a user-writable directory. PostgreSQL 17–19 also install versioned commands such as `psql-17` and versioned include, library, and share paths. Ruby 4.1 no longer requests removal of older Bundler installations. These instructions appear for direct installs and dependencies.

For fontconfig, the install review reports that font cache creation is deferred
until first use. To use the bottle's supplied font directories and matching
rules, set `FONTCONFIG_PATH=/opt/bru/etc/fonts` in the
environment of the application using fontconfig. The first font lookup can
then populate the user's cache. IrnBru recognizes the exact 2.18 and 2.19
recipes and skips both shared cache deletion and cache warming. The signed
catalog keeps the 2.18 bottle and recipe from `legacy-fontconfig.json` in
`pins` for older workers. Updated workers select the complete `fontconfig`
record from the same signed payload.

Relocation preserves the bottle's path conventions. Public prefix references
remain public, `opt` references select the active formula, and explicit Cellar
references map to versioned `pkg` paths. Preparation rejects unresolved build-prefix
and staging paths. A tap bottle can use an immutable alias for an explicit keg
reference when its full path does not fit.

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
- **Timeout:** Refresh inventory first. Installation may have completed.
- **Tool running.** To upgrade the active generation, confirm the named packages in the app or pass `--allow-running` to `bru upgrade`. Restart the processes to use the new generation. Unattended updates wait until the tool exits.
- **Signature, receipt, content or ownership validation failed:** stop and report
  the error. Do not bypass checks, change ownership, or re-sign the installed
  payload.

The package store protects against modification by ordinary user processes.
It does not contain a root/kernel compromise or make installed code trustworthy.
After a supported Target receives a credential, it controls that credential in
its memory. See the shared [security model](https://github.com/automic-vault/automic-vault/blob/main/docs/domain-language.md).

## Installation steps

Declarative mkdir, touch, copy/move/remove, write, text replacement, and confined
symlink creation (including source globs) are supported without package-name
allowlisting. Existence and platform guards are supported. General permission
changes, arbitrary execution, service management and writes outside the keg are
not supported. Unknown scripts abort; they are not silently skipped.

IrnBru rejects Container's recipe because its shutdown script has no execution exemption.

See [ADR 0042](../ADR/0042-generic-preparation-and-reviewed-script-exemptions.md).

## Formula services

Open **Services** below **Packages** to see eligible installed formulae and the current user’s managed jobs. **Status** shows whether the process is running. **Starts at Login** shows whether launchd will load it at the next login. Stopping an eligible formula leaves its row available for the next start.

The same controls are available through `bru services`, the `brew` compatibility command and `bru --brew services`. For example, with memcached installed:

```sh
bru services list --json
bru services run memcached       # current login session
bru services start memcached     # also start at future logins
bru services info memcached
bru services restart memcached
bru services stop memcached      # stop now and unregister
```

The helper reviews service changes. Eligible core receipts describe an immediate job with a regular executable in the keg’s bin or sbin directory, literal arguments, optional always-keep-alive behavior and an optional prefix working directory. New installs and upgrades record this metadata. A request for an unsupported descriptor reports the field that needs support. Scheduled jobs, custom service files, stateful database setup and system-wide daemons are outside this release.

A successful start means launchd accepted the job. Check `bru services info memcached` for the current process and last exit code. If the job is loaded but keeps exiting, check for another process listening on its port. For memcached, use `lsof -nP -iTCP:11211 -sTCP:LISTEN`. A running job can still show a previous exit code after recovery.

If launchd rejects a start, check Login Items in System Settings and retry as
your login user. Running the command as root would target a different account.
If the helper disconnects during a service change, check Services or
`bru services info FORMULA` before retrying. The change may have completed.

Stop running services before uninstalling their packages. Login jobs check the pinned receipt at launch. After a package changes, restart its service to use the new generation.
If a different account uninstalls a formula while you are logged out, a stale
job can keep retrying at login. Use `bru services stop FORMULA` from your own
account to remove its registration even if the formula is missing.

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

If a foreground package operation cannot reach the package service or privileged
helper, it can open IrnBru with an Enable/Repair Privileged Helper dialog. Setup
requires a separate click and any system approval macOS requires. Retry the CLI
command after setup; IrnBru does not replay it automatically. Background update
checks do not open this dialog. The `irnbru://setup-helper` URL only presents setup
and accepts no command, package, credentials or authorization parameters.

## Migrating from Homebrew

The picker selects explicitly requested formulae and packages that provide
executable links in Homebrew’s `bin` or `sbin`. It also offers former core
dependencies with executables in their own `bin` or `sbin` directories when
no installed formula or cask lists them as a runtime dependency.
For example, a linked `python3.14` appears even when a cask installed it.
IrnBru resolves the dependencies of your selection from its own catalog.

Onboarding requests one install review for core packages, hardened tools and
taps together. For taps, the review lists the command paths IrnBru expects
from the existing Homebrew links. The helper checks the prepared files against
those paths and the pinned formula source. Additional downloads, unexpected
files, hooks or changes to running packages can require another review.
The installer checks the remaining packages against the same approval and
installed inventory when a build fails.

Under **After migration**, the default **Uninstall Migrated Packages** runs
`brew rm` to remove
successfully migrated formulae and the official Google Cloud CLI cask
(including its companion tools). It also removes newly unused dependencies.
For example, if Homebrew keeps the Google Cloud cask, cleanup keeps the
Python version it requires. Other casks, explicitly requested dependencies
and dependencies still in use stay installed.

Choose **Do Nothing** to keep Homebrew untouched. **Move Homebrew to Trash**
moves all of `/opt/homebrew` to Trash after a successful migration. IrnBru
asks for separate confirmation if anything was skipped or needs manual migration.
The results page lets you review remaining packages after a partial migration.

## Check a Homebrew migration

Open a new Terminal window and run `/opt/bru/bin/bru doctor`. It checks helper
registration and connectivity, the installed CLI, and the system path entry.
It checks whether `/opt/bru/bin` comes before Homebrew in both the current
`PATH` and a fresh login shell, then checks a sample of commands in that shell.
If only the current `PATH` is stale, open a new Terminal window. If both checks
pass but Bash or Zsh still runs Homebrew binaries, run `hash -r` to clear cached
command paths. Other apps may set their own `PATH`. Run doctor
inside a Git repository to include its local signing settings.

Doctor reports findings without changing your configuration. Exit status 1 means
a setup or command lookup check failed or could not run. An explicit Git signing
key is advisory because you may have selected it intentionally.
