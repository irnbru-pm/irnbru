# IrnBru integration plan

Current delivery plan, updated December 2, 2026. The original AV5 stages are
retained in [the historical plan](../Archive/Plans/implementation-plan.md). Their validation files
record what was tested at that time; their old “remaining” lists are not the
current backlog.

IrnBru is a package manager with protected installations and per-tool credential
and execution integrations. Package installation alone grants neither credential
access nor general execution authority. Start with one reliable Mac; relay work
remains deferred.

## Delivered foundation

- The actual Rust `bru` is embedded in `/Applications/IrnBru.app`. It resolves
  Homebrew core bottles and uses the patched gh Isotope override. The standalone
  mutation backend and temporary Swift package CLI are not shipped.
- The menu helper owns approvals and the model; the AppKit app presents it.
  Authenticated IPC separates the app, package CLI, helper and root publisher.
- A dedicated unprivileged account prepares complete bottles in isolated jobs.
  The publisher validates provenance, contents and the dependency closure;
  one-use installation approvals bind the concrete job and requester connection.
- Homebrew payloads use `/opt/bru/pkg/<name>/<version_revision>` and preserve
  public/opt runtime references. gh, AWS CLI and bru retain digest-based stores.
  Receipts bind exact contents; published payloads remain protected and retained.
  See [ADR 0055](../adr/0055-versioned-homebrew-kegs.md) for activation tradeoffs.
- Bottle installs publish live configuration into `/opt/bru/etc`. Unedited files
  advance on upgrade. Edited files keep their contents and receive the incoming
  default alongside them as `*.default`. Variable data remains in `var.example`.
- Packages lists all installations and versions. Separate tool pages contain
  credential and Authorization Gate controls. There is no jq-specific sidebar
  entry. Refresh checks updates and reloads inventory through one native toolbar action.
- Homebrew update discovery is read-only, bounded, and reports per-package
  failures. gh/AWS discovery continues to use the app's reviewed catalogs.
- Local gh, AWS, SSH Agent, GPG Signing, and Blessed Script/reblessing flows are
  implemented. Existing internal signing and Keychain identifiers are retained.
- Development builds preserve an unchanged registered installer and request
  administrator access only when its inputs require replacement.

Evidence: [isolated publication](../Archive/ADRs/0030-isolated-bottle-installation-jobs.md),
[package layout](../Archive/Validation/pkg-layout-validation.md), [keg examples](../adr/0034-keg-local-supplied-examples.md),
[update discovery](../Archive/ADRs/0035-read-only-homebrew-update-checks.md).

## Delivered increment: Homebrew upgrades

Implemented `bru upgrade FORMULA...` and Upgrade on a selected Homebrew package.
The same isolated preparation and approval path resolves a fresh candidate and
its dependency closure. Review old/new versions and generations, changed
public paths, and retired links. All upgrades require explicit review; automatic
Homebrew updates remain separate work. Toolbar Upgrade processes all known
available updates sequentially, including gh/AWS catalog updates. The context
menu provides per-package Upgrade only when outdated, and Uninstall.

Only links owned by verified active receipts may be replaced. Recheck the exact
state before committing, defer observed running tools, durably record the
approved transition, and recover interrupted activation by rolling that exact
transition forward. Retain every old payload and dependency generation.
See [ADR 0036](../Archive/ADRs/0036-homebrew-generation-upgrades.md) and the
[current validation record](../Archive/Validation/homebrew-upgrade-validation.md).

Verified evidence (automated boundary tests plus signed live tinyproxy activation):

- Initial install cannot replace an existing generation; upgrade requires an
  installed package. Unmanaged paths and changed state are rejected.
- Approval binds operation, contents, job, connection and state; cancellation or
  disconnect cannot activate a prepared candidate.
- Retired command links disappear without deleting payloads. Interrupted
  activation recovers only the approved old/new targets.
- A running executable defers normal activation. A launch racing the final scan
  still loads its old dependency generation, including a later lazy load.
- Signed app/CLI preparation and review work against the real daemon. Record
  which live upgrade, no-op and cancellation cases were actually exercised.

## Remaining local product work

1. Branding/help and installer diagnostics are reconciled. The
   [compatibility guide](../Packages/package-compatibility.md) documents bottle support,
   runtime path exceptions and recovery. See the [polish validation](../Archive/Validation/polish-validation-2026-11-11.md)
   for completed UI checks and remaining accessibility/display checks.
2. The [local regression pass](../Archive/Validation/local-product-regression-2026-11-11.md) is complete,
   including concurrent approvals, interruption/recovery, signing/IPC checks and
   performance samples. Complete its remaining release checks: dedicated VoiceOver,
   logout/login, real AWS STS/MFA, clean-machine testing and longer energy profiling.
3. Handle caller cancellation consistently across approval gates. If the caller
   aborts a tool call while its approval is pending (including process exit or
   connection loss), invalidate that exact request and promptly remove its approval
   window from the screen. Increment an in-memory Canceled counter in the menu
   bar exactly once, separately from automatic denials and manual approvals; do
   not introduce persistent history. A late approval or duplicate cancellation
   must neither authorize the canceled operation nor count it again. Preserve
   the existing commit boundary for operations already committed. Verify caller
   aborts, disconnects, concurrent requests, and approval/cancellation races;
   unrelated approval windows must remain open. This does not add a timeout.
4. Decide release packaging and rollout after the local product passes. Existing
   AV4 user migration remains separately scoped and must preserve credentials
   and policies.
5. Delivered [post-migration diagnostics](../Packages/package-compatibility.md#check-a-homebrew-migration) via `bru doctor` and the onboarding completion screen.
6. Delivered shared live configuration under `/opt/bru/etc`, including upgrade
   comparison with retained sealed package defaults and publication from legacy
   receipts. New bottles relocate prefix configuration references to that directory.
   The activation journal covers configuration publication alongside package links.
   Verified untouched and edited upgrades, including `.default`, and replayed the
   complete Python 3.15.2 bottle installation into a temporary store. On the live
   helper, `bru i python` installed 3.15.2 and pip’s certificate link resolved to
   `/opt/bru/etc/ca-certificates/cert.pem`. In a fresh shell, pip downloaded
   `six==1.17.0` from PyPI with its cache disabled. Recreating the venv in place
   without `--clear` preserved the import, and `pip check` passed.

7. In approval dialogs that rely on an enrolled `/opt/bru` path, identify the
   executable and explain that a process running as root can replace it. Use the
   actual verification method so vendor-signed launchers installed in the same
   directory receive the usual signed-launcher presentation.
8. Ask for confirmation when the user chooses menu-bar Quit while a persistent
   gate is running or an approval request is pending, including one from a
   Blessed Script. Name the active gate or pending approval so the user can see
   what quitting would interrupt. Make **Keep Running** the default and preserve
   the active work if selected. Verify that **Quit** stops the services and
   that quitting while idle skips the prompt.

### Approval window UI polish before 1.0

- [ ] Give package and authorization approvals a consistent layout, typography,
  spacing and button placement. Make the requested action, its requester and the
  scope of approval easy to read at a glance. Keep commands, paths and other
  details available for inspection before the user decides.
- [ ] Review a short request and a request with long commands, paths or package
  lists in light and dark appearances. Verify that the decision buttons stay
  visible, keyboard focus follows the reading order, and VoiceOver announces
  the request and available actions clearly.

### Planned classification of nested Verified Launchers

Codex's GitHub rule should cover a managed `gh` command that Codex launches.
When Codex runs `npm i` and an install hook calls `gh`, the helper should
apply Codex's rule only if the user has endorsed npm under Codex. Classify
the route when a protected operation is requested. Starting npm or opening
a shell should itself require no nesting prompt.

| Observed route | How to evaluate the `gh` request |
| --- | --- |
| Codex → gh | Use Codex's GitHub rule for the requested operation. |
| Codex → shell → gh | Treat a verified shell that simply dispatches the command as transparent. |
| Codex → Python → gh | Treat a verified, fixed Python adapter that only forwards the invocation like the shell dispatcher. Inline Python, modules and repository scripts that can choose what to run require their own verified identity and endorsement to inherit. |
| Codex → shell → npm i → lifecycle shell → gh | Attribute the hook to npm. Endorsing npm under Codex explicitly includes npm's lifecycle commands. Show that consequence when saving the endorsement. |
| Codex → npm → another tool → gh | Require an endorsement for the additional nested tool too. A shell between those tools leaves the same boundary in place. |

Start from the authenticated target and account for every intervening execution
before applying a Verified Launcher's grants. For interpreted tools, verify the
entry point as well as the runtime (for example, the installed npm CLI and its
Node runtime). A transparent dispatcher must have verifiable launch evidence
binding its input to the specific child invocation, including any startup code.
A shell name, a signed Python binary or command-line text alone cannot establish
that. Capture representative Codex shell and Python launches, including shell
`exec`, to establish which routes the helper can prove. Where ancestry loses a
hop, require a trusted launch record or evaluate the request without inherited
grants.

Store endorsements under the parent Verified Launcher and match the ordered
chain of nested identities. At the first unendorsed or unidentifiable boundary,
apply the gate's ordinary review or denial policy without the parent's grants.
Show the tool responsible in the approval, with transparent wrappers collapsed.
Endorsement permits the existing gate rule to apply only within its scope.
Bind repeat approvals to the classified route and recheck endorsements on reuse.

Verify the routes above with an actual npm lifecycle hook, both before and
after endorsement. Repeat after revocation and from a different parent.
Confirm that a direct Codex approval window cannot authorize the hook, and
that a substituted script or ambiguous interpreter invocation requires review
or denial even while a matching direct grant is active.

## Release gate for launcher and helper versions

- [ ] Give each IrnBru-managed component its own monotonically increasing
  internal version, independent of the app release and any upstream tool
  version. This includes the AWS credential launcher (`IrnBruAWS`, installed
  as `aws`), the separate `bru` CLI, and each shipped helper. Record component
  versions in the release catalog and installed receipts.
- [ ] Ship version-based update decisions from the first public release.
  A newer upstream version or internal component version makes an update
  available. Rebuilding or re-signing the same versions must leave them
  current. Never use binary equality or digest differences to decide whether
  an update is due, including for legacy receipts. Define their migration
  before launch. Continue verifying digests and signatures for integrity.
- [ ] Make `Scripts/publish.sh` compare each component's source, shared
  dependencies and build inputs with the previous published release. If a
  change affects a component and its internal version has not increased,
  stop publication and name the component that needs a bump. Apply the same
  check when finishing a draft release.
- [ ] Verify the AWS CLI case end to end. With upstream fixed at `2.39.3`,
  a rebuild alone must offer no update. Bumping only the launcher must offer
  one clearly labeled launcher update and clear it after installation.

## Required installer review before release

Before go-live, record the decision and test result for each case. For any
retained limit, document what resource it protects and when the installer can
first tell the request will exceed it.

- [ ] **Explicit package count.** Start with 2,048 explicitly installed packages
  and request one more. Review the store-wide ceiling. Verify that any rejection
  happens before public links change and that restarting the installer leaves
  recovery able to finish.
- [ ] **Timeouts and completion reporting.** Exercise a delayed approval, a
  healthy install making progress beyond ten minutes, and a stalled worker.
  Reconcile the worker and installer deadlines with the helper’s 620-second
  request timeout. Verify what the caller sees if publication commits just as
  the reply times out.
- [ ] **Reused dependency size.** Install a small package whose existing
  dependencies take the resolved graph over 4 GiB. Distinguish bytes newly
  extracted or staged from installed bytes that only need verification.
- [ ] **Recovery journal size.** Exercise an upgrade whose new manifests fit
  the 32 MiB allowance but whose old and new receipts, base64 encoding and link
  map take the journal over 64 MiB. Review the journal format and when its size
  is checked. Verify that every committed journal can be replayed after a crash.
- [ ] **Running dependencies.** Start a process from a reused dependency after
  approval and before publication. Check that an unchanged generation can stay
  in use, and separately test the policy when its active generation will change.
- [ ] **Approval invalidation.** Change an unrelated package’s explicit-install
  status during preparation, then repeat with a conflicting destination link.
  Review whether the whole-inventory comparison is needed. Verify that changes
  to approved bottle contents, protected files or affected link ownership are
  still detected before activation.

## Independent Isotope maintenance

Start with gh under irnbru-pm without moving Automic Vault repositories. Follow
the [Isotope release plan](../Archive/Plans/isotope-release-plan.md) for source bootstrap, exact
release provenance, controlled signing and the later pinned-artifact transition.

## Next increment: third-party tap formulae

Support explicitly enrolled taps through an IrnBru-maintained Homebrew formula
DSL running in Ruby. Keep core on its JSON path. Support bottles and vendor
archives on Apple Silicon; see the [bottle survey](../Packages/tap-parser-survey-2026-11-23.tsv)
and [vendor archive survey](../Packages/tap-vendor-archive-survey.md) for the initial cases.

1. **Resolve a pinned formula.** Enroll the repository explicitly. Bind the
   qualified name, aliases, tap commit and formula path throughout dependency
   resolution, approval, inventory and updates. Load the read-only tap snapshot
   with a pinned Ruby runtime and our DSL in a fresh sandbox, active before
   the first Ruby file loads. Allow local helpers such as AWS's
   `require_relative` inside the snapshot. Give resolution private scratch
   space and no network, credentials or access to the live prefix. Validate
   its output independently, including artifact URL and digest, target,
   dependencies, conflicts, keg-only status and required hooks. Report unknown
   DSL calls with the source location. Verify that the CLI works on a Mac
   without Homebrew installed.
2. **Prepare the approved graph.** The trusted supervisor fetches and verifies
   the approved artifacts. Launch each Ruby install with a fresh profile, one
   writable unpublished keg and scratch, read-only approved inputs and
   dependencies, and no network or credentials. Pour bottles without invoking
   their source-build method. For vendor archives, start with Railway's copy
   and Terraform's supplied completion text. Preserve privileged validation,
   sealing and publication. Exercise install, outdated, upgrade and uninstall,
   including a collision with core and an upgrade that changes the tap commit.
3. **Make execution explicit.** Report required post-install hooks as unsupported
   in the first increment. A recipe that tries to execute a staged program
   must stop before it runs. For the Bun increment, surface the concrete
   executable and invocation in review and bind authorization to that artifact
   and operation. An invocation first discovered during preparation requires
   a new review before retry. Descendants inherit the same confinement. Test
   denies for writes to sibling kegs, the live prefix and user files, and for
   network or credential access.

### Deliverable: re-entrant daily DSL compatibility script

Build `Scripts/check-tap-dsl` alongside the DSL and fixtures. The daily agent
invokes this command and reports its findings. The script owns discovery,
execution, comparison and reporting so a developer can reproduce the same run
locally. Deliver the daily invocation after the checker passes its recovery tests.

- **Inputs and resume.** On a new run, resolve exact commits for Homebrew/brew,
  homebrew/core, the tap fixtures and IrnBru. Record the target macOS/architecture,
  Ruby and checker versions and comparison configuration in a manifest. Print
  the run ID and a replay command. Calling again after interruption resumes
  the same manifest, even if upstream moved overnight. Checkpoint completed
  cases atomically, retry incomplete cases, and coordinate overlapping callers.
  Replaying a completed run returns its report. A changed input creates a new
  run; a transient fetch failure leaves the check incomplete.
- **Core comparison.** On each supported target, compare our evaluated model
  with pinned Homebrew's own evaluation of the same core recipes. Cover the
  whole catalog, including new formulae. Compare versions/revisions, bottle or
  source choice, digest, dependencies and their kinds, requirements, conflicts,
  keg-only behavior and hook presence. Record expected capability exclusions
  explicitly. A successful evaluation with a wrong field is a mismatch.
- **Tap and installation comparisons.** Keep pinned regressions and compare the
  latest tap revisions daily. Use Terraform for static writes, AWS EC2 Instance
  Selector for a local JSON provider, Dart for wrappers, Bun for subprocess
  review and MongoDB for hook rejection. Run representative permitted installs
  using identical inputs in disposable environments with each implementation.
  Compare normalized paths, bytes, modes and symlink targets. Verify explicit
  denial for unsupported cases. Confine upstream evaluation on the reference
  side too; the checker needs no publishing or signing credentials.
- **Agent handoff.** Write a machine-readable report and short summary with
  counts by outcome, newly introduced or resolved differences, and per-case
  replay commands. Distinguish matching behavior, expected exclusions, semantic
  drift and infrastructure failures. Return distinct exit statuses for clean,
  drift and incomplete runs. A first run reports all differences. The daily
  check must never bless a new baseline, advance package pins or broaden
  permissions automatically. The existing daily post-install pin checks below
  still apply.
- **Acceptance.** Inject a wrong dependency into a fixture and verify the
  report identifies the exact field. Interrupt a catalog run, resume after an
  upstream ref changes, invoke it concurrently, and replay a finished run.
  Verify one consistent report for the pinned inputs and that failed or
  unvisited cases cannot produce a clean result.

## Binary casks

IrnBru supports official Homebrew casks whose binary artifacts can be installed
inside the protected prefix. See the [binary cask criteria](../Packages/package-compatibility.md#binary-casks)
for supported archives, artifacts and declarations. General cask support remains
out of scope.

## Deferred

Remote Mac/iPhone approvals; general execution-control expansion; npm protections;
services, source builds and incompatible hooks; physical generation
deletion and cleanup. No system `/etc` or `/var` publication is planned.
Automatic Homebrew update policy and same-version rebuild discovery remain
deferred. Bulk toolbar upgrades keep the existing per-operation review boundaries.

Profile installs and upgrades with already-installed dependencies. Measure elapsed
time, inventory scans and bytes hashed during review, sealing, activation and
recovery. Use those measurements to eliminate repeated reads of the same
protected files within a transaction while preserving approval invalidation,
tamper detection and independent verification after a crash.

The original first milestone—install jq from Homebrew and gh from its Isotope
through one protected package manager—is delivered. Expand package compatibility
and deeper credential/execution integrations independently, one reviewed tool at
a time, keeping patches minimal.

## Deferred: package provenance verification

Planned only; do not implement in the current increment.

Today, Homebrew bottle downloads are checked against the SHA-256 declared in
formula metadata, including dependencies. Prepared files are hashed again during
privileged publication after relocation. HTTPS, core-only source restrictions,
isolated preparation and exact approval binding remain in place. Isotopes use
pinned hashes and their existing signing checks.

The remaining trust gap is authenticating the expected bottle hash: the current
Homebrew path consumes ordinary formula JSON over HTTPS without verifying its
JWS signature or bottle build attestations. Recording a metadata digest identifies
those bytes; it does not authenticate their publisher.

Implement in this order when this work is resumed:

1. Verify Homebrew's signed JWS metadata against trusted signing keys before using
   its bottle digests. Define key rotation and metadata freshness/rollback policy.
2. Verify bottle provenance attestations against the downloaded digest and the
   expected Homebrew build repository/workflow identity, including the applicable
   Sigstore transparency evidence. A valid signature from an arbitrary builder
   is insufficient. Define explicit behavior for unavailable or missing evidence;
   verification failures must not silently downgrade to checksum-only installs.
3. Record verification evidence in protected receipts, linking the original bottle
   digest and authenticated provenance to the relocated generation. Preserve the
   existing prepared-file verification and approval binding.

Use [Homebrew's security and supply-chain documentation](https://docs.brew.sh/Homebrew-Security-and-Supply-Chain)
as the starting reference. Test tampered metadata/artifacts, wrong signer or build
identity, mismatched subjects, missing evidence, and key rotation when implementing.
These checks establish origin and integrity, not that upstream code is harmless.

## Node compatibility increment

Implement the reviewed preparations in [ADR 0038](../Archive/ADRs/0038-reviewed-node-preparation.md):
CA trust snapshots, immutable Node/npm runtime assets, and exact dependency paths.
The CLI requests installation over authenticated XPC; Rust prepares in the
isolated worker, and Swift retains approval and privileged publication authority.
Unknown hooks remain rejected. Delivered and live-tested on November 11, 2026:
Node installation and reviewed generation upgrade, npm/npx local-package smoke,
registry HTTPS, rejection of untrusted TLS, and protected payload permissions.
See ADR 0038 for the exact validation scope and remaining native-addon coverage.

### npm self-update in 1.0

Ship Node through IrnBru's existing package path. IrnBru installs npm's complete
JavaScript distribution and exposes its npm and npx entry points. **Updating
npm independently of Node is a 1.0 release requirement**.

Support the ordinary npm self-update workflow, such as
`npm install --global npm@<version>`, as the invoking user. Resolve the new npm
version for the active Node runtime, stage the complete distribution, and
activate npm and npx together through IrnBru's package update path. Keep the
previous installation usable if the update fails. Ordinary project installs
continue to use npm directly.

Verify a self-update from an older npm to a compatible newer version, then open
a fresh shell and check both entry points, run a local package with npx, and
confirm that Node's version and executable path stayed the same. Exercise an
incompatible npm version and an interrupted update. A subsequent Node upgrade
should preserve the separately updated npm when the two versions are compatible.

## v2: Prefer signed vendor packages and delegate to ecosystems

Offer a preference for a verified, codesigned vendor distribution when one is
available for a requested Homebrew formula. Show the selected source before
approval. In 1.0, each reviewed Isotope already specifies its distribution.

When the user opts into ecosystem delegation, offer uv for a requested Python
interpreter and rustup for a requested Rust toolchain. Show which manager will
install the requested version and where the user can subsequently update or
remove it. IrnBru manages the installation of the manager itself. The manager
owns the runtimes it downloads and selects versions using its normal project
and user settings. Keep formula dependencies bound to the versions and paths in
their approved package graph, regardless of this preference.

| User request | Planned behavior | Release check |
| --- | --- | --- |
| Install a Python version | Use uv's managed Python installation. Reuse an existing matching uv-managed interpreter and let projects select it with their Python version pin. | Install two Python minors, create a virtual environment with each, and verify the interpreter version and path from inside each environment. Repeat an install with the requested version already present. |
| Install a Rust toolchain | Use rustup for toolchains, components and targets. Preserve the user's default toolchain when satisfying a project's toolchain file. | Install stable and a project-pinned toolchain. Verify which rustc and cargo run inside and outside the project, then update stable and confirm the project still selects its pin. |

### Node through nvm

Add nvm as a delegated Node provider. Verify the code signature
of the selected `node` executable on installation and when switching Node
versions. That signature covers the executable. npm consists of separate
JavaScript files, so IrnBru must install and update npm itself, even when nvm
supplies Node. Before shipping this stage, switch between two nvm-managed Node
versions in fresh shells and confirm that npm and npx use the intended
IrnBru-managed distribution with a compatible, verified Node runtime. Evaluate
mise separately if another Node provider is needed.

## Generic preparation and relocation

Implemented the typed formula-JSON runner and generic
path/dependency relocation (ADR 0042). Unsupported steps abort. Script execution
requires a reviewed exact-content and exact-invocation exemption; initially only
the CA bundle script. Remove container's manual-success exception and Node,
OpenSSL and uvwasi hook/runtime adapters. Keep legacy receipt decoding for
installed generations.

Validation: 53 Rust library tests, four isolated-operation tests, and 66 Swift
installation tests passed. The complete Node dependency graph prepared and passed
Swift sealing validation. The real CA script also passed preparation under the
isolated account, with unrelated file access and unlisted execution denied.
Live Node execution with the new relocation aliases remains to be tested after
an approved installation. Script exemptions inherit the job sandbox's writes
and download network access; they do not get a separate per-keg sandbox.

### Required post-install compatibility before 1.0

The December 2, 2026 preflight audit found that unsupported hooks blocked 14 of
the top 200 entries in Homebrew’s 30-day install-on-request ranking, including
seven of the top 100. Some failures appeared only when resolving a dependency.
[Homebrew install-on-request rankings](https://formulae.brew.sh/api/analytics/install-on-request/30d.json)

Start with GnuPG and Redis, then Ruby. For each row, install through the signed
helper and exercise the listed workflow as the installing user. Track other
unsupported formulas in the compatibility guide through the catalog audit below.

| Package or dependency | Hook work | Release check |
| --- | --- | --- |
| GnuPG | Handle the request to terminate `gpg-agent` on install or upgrade. Determine when an existing agent needs restarting. | Install and upgrade GnuPG with an agent already running. Verify signing with a test key, and install Poppler and `pass` through their normal dependency paths. |
| Redis | Apply the requested `0755` mode to Redis modules and preserve the required permissions through sealing. | Start a temporary Redis instance and load a shipped module as the installing user. |
| Ruby | Handle Bundler cleanup in the shared prefix and the conditional Ruby dylib ID change. | Upgrade Ruby with an existing user-installed gem, run Bundler, and verify CocoaPods and fastlane start. |
| GCC | Support `configure_gcc_runtime` and relocation of its runtime libraries. | Compile and run a program with the installed compiler. Install the Homebrew NumPy, R and Open MPI formulas and exercise their runtimes. |
| D-Bus | Support creation and reuse of the machine ID requested by `dbus-uuidgen`. | Verify the ID survives reinstall and upgrade. Install Qt and OpenCV; import OpenCV to exercise its GCC and D-Bus dependency graph. |
| PostgreSQL, MySQL and MariaDB | Handle database initialization. PostgreSQL 17 and 18 also need versioned directory and command links. Cover supported PostgreSQL 15–18 and MySQL 8.4 alongside the current MySQL and MariaDB formulas. | For each family, initialize an empty data directory, create and query a table, and verify its data survives reinstall. Exercise upgrades with existing data and check the versioned PostgreSQL commands. |
| PHP and Composer | Support `configure_php` using the shared `/opt/bru/etc` configuration. | Install PHP directly and Composer as a fresh request. Check `php --ini`, run a PHP script, and install a dependency in a disposable Composer project. |
| Zig | Support the versioned LLVM dependency’s `configure_clang_system` step. | Install Zig through Bru and compile and run a small program with `zig cc`. |
| Python 3.10 and 3.11 | Support the older bottles’ `bootstrap_cpython` step. | For each minor, create a venv with its versioned interpreter, install a package with pip, recreate the venv in place and import the package. |

### Planned formula pins and daily post-install checks

- [ ] Audit post-install hooks across the full in-scope Homebrew core catalog,
  including hooks reached through dependencies. Inventory the hooks against
  current preflight and installer support. For every gap, either implement and
  test reviewed support or document the affected formula, unsupported hook, and
  install behavior in the [compatibility guide](../Packages/package-compatibility.md).
  Finish the audit only when every in-scope hook has a verified disposition.

Pin each formula that needs custom post-install handling, including a reviewed
script exemption, to its reviewed formula revision and bottle digest for each
supported target. Apply the same pins when resolving direct installs, upgrades
and dependencies.

Run both checks daily against the upstream Homebrew core catalog:

- For each pinned formula, compare the upstream post-install recipe, script
  invocation and bottle script contents with the committed review inputs.
  When the formula or bottle changes, report the diff so a maintainer can
  verify the existing handling or update and test it before advancing the pin.
- For every other formula, including new entries and formulae with no previous
  post-install, check the current recipe against the installer's preflight
  rules. Report newly unsupported steps with the formula name and offending
  operation so a maintainer can review whether custom handling is needed.

The daily job reports changes. Advancing a pin or granting a script exemption
requires review. Unsupported recipes continue to fail preflight.

## Delivered increment: uninstall

Implemented reviewed `bru uninstall FORMULA...` / `bru un` following
[ADR 0043](../adr/0043-reviewed-package-uninstall.md). Homebrew bottles and
gh/AWS use their existing receipt formats. Remove verified public
links and active inventory entries; retain protected generations and relocation
aliases. Refuse active dependents outside the requested set. Keep credentials,
policies and user configuration. This is not disk cleanup or credential revocation.

The transactional store, signed IPC/Approval, CLI and Packages toolbar are wired.
71 Swift installation tests and 53 Rust library tests pass. Signed live checks passed for absent-package success, dependent refusal and
user-approved jq removal. jq was restored after an authenticated repair because
its legacy dependency blocked ordinary reinstall; see ADR 0043 for that limit. Uninstall performs
no service teardown or lifecycle scripts; the review states that limitation.

### Supported Rust CLI surface

Release builds support `install`, `upgrade`, `uninstall`, `list`, and `outdated`,
with unique prefixes and aliases `ls`, `rm`, and `od`. Debug builds additionally
expose `plan` (`p`) for inspecting dependency resolution; release builds reject it.
The default Rust build uses the integrated XPC client. Standalone publication,
execution environments, service management, and the old standalone installer/docs
were removed (ADR 0044). Homebrew update discovery serves both the app’s internal
read-only request and the public `outdated` command.

Approval ordering now follows [ADR 0048](../adr/0048-approve-resolved-bottles-before-preparation.md): resolve the exact graph, approve, then download and prepare. Generated file paths are validated after approval rather than shown before it.
