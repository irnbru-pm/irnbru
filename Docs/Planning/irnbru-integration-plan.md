# IrnBru integration plan

Remaining work as of December 4, 2026.

## Remaining local product work

1. Complete the accessibility and display checks in the [UI validation record](../Archive/Validation/polish-validation-2026-11-11.md).
2. Finish the [release regression pass](../Archive/Validation/local-product-regression-2026-11-11.md):
   dedicated VoiceOver testing, logout/login, real AWS STS/MFA, a clean Mac and
   longer energy profiling. Exercise a live Homebrew upgrade that changes a
   dependency and record the cancellation result.
3. Decide release packaging and rollout after the local product passes. Existing
   AV4 user migration remains separately scoped and must preserve credentials
   and policies.
4. In approval dialogs that rely on an enrolled `/opt/bru` path, identify the
   executable and explain that a process running as root can replace it. Use the
   actual verification method so vendor-signed launchers installed in the same
   directory receive the usual signed-launcher presentation.

### Onboarding and release regression checks

- [ ] On a clean Mac, set up Homebrew with a test GitHub account and AWS profile,
  then migrate both through onboarding. Watch the progress count during a
  multi-package migration. In a fresh terminal and a relaunched GUI agent,
  check which `gh` and `aws` executables run and verify the account identity
  through each managed tool. Use the results to check the onboarding PATH advice.
- [ ] Select an unsupported RSA key during SSH setup. Verify the UI explains
  which encrypted OpenSSH keys IrnBru accepts and how to enroll one. Follow
  the [SSH guide](../Integrations/ssh-agent.md) with a supported key and verify
  signing still works with the encrypted key file in place.
- [ ] Queue a burst of GitHub CLI approvals and approve them in succession.
  Record the request count, click-to-dismiss times, and app and helper CPU use
  during the burst and after the queue drains. Check that the next card accepts
  input promptly and CPU use returns to baseline.

### Completed: menu-bar Quit

Menu-bar Quit names the work it would interrupt: the running SSH agent, a
registered Blessed Script gate, an open approval window, or a pending credential,
script, or package approval. **Keep Running** is the default. **Quit** stops the
helper services and closes IrnBru. Quitting while idle skips the confirmation.

### Completed: caller cancellation

Disconnecting a caller invalidates its outstanding approvals. Other connections
from the same process keep their requests. The helper also checks for process
exit while a decision is pending. Each canceled manual review increments the
session-only **Canceled** menu-bar count once. A late decision cannot approve
the request. A disconnect after commit leaves the committed operation intact.

Approval cards normally close on cancellation. An open configuration menu or
sheet stays available until the user finishes configuring the gate, including
for Blessed Scripts. The underlying request is already invalid. Package
approval-only windows close; package progress windows can show the failure
with a **Close** button. There is no approval timeout.

[Helper race tests](../../Tests/IrnBruHelperTests/CallerCancellationTests.swift)
cover sibling connections, duplicate disconnects, process exit, a late click,
configuration, and disconnect during authentication.
[Transaction tests](../../Tests/IrnBruAuthorizationTests/AuthorizationTransactionTests.swift)
cover cancellation on both sides of commit. The live dependency-changing
Homebrew upgrade remains part of the release regression pass above.

### Approval window UI polish before 1.0

- [ ] Give package and authorization approvals a consistent layout, typography,
  spacing and button placement. Make the requested action, its requester and the
  scope of approval easy to read at a glance. Keep commands, paths and other
  details available for inspection before the user decides.
- [ ] Review a short request and a request with long commands, paths or package
  lists in light and dark appearances. Verify that the decision buttons stay
  visible, keyboard focus follows the reading order, and VoiceOver announces
  the request and available actions clearly.
- [ ] Exercise a one-time approval, a timed approval window, and a persistent
  launcher rule. Before confirming, the user should be able to tell which
  future requests each choice covers. Verify that the default action grants
  no persistent permission and that broadening a saved rule shows the added
  authority and requires confirmation.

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

Use the verified lifecycle-hook case in the launch copy and
[Node guide](../Integrations/node.md). Explain that project-local `npm i` runs
directly, how managed global npm installs are prepared, and what approval the
user sees when a project hook calls managed `gh` with and without endorsement.

## Publishing and updating IrnBru

- [ ] Publish a GitHub build provenance attestation for the distributed,
  notarized DMG and a software bill of materials (SBOM) for its contents.
  Compare the SBOM with the bundled helpers, runtimes, and dependencies.
  Download the release, verify the attestation against the DMG digest and
  IrnBru repository, and check that the SBOM identifies that same release.
  Exercise both new and resumed drafts through [the publisher](../../Scripts/publish.sh).
- [ ] Decide and document how a user on IrnBru 1.0 gets the next app release.
  Include where they see release notes and whether **Upgrade All** includes
  the app. Rehearse the chosen path with two signed builds and verify the
  updated app and helper work together afterward.
- [ ] Review the public README, onboarding copy, compatibility guide, and
  [1.0 architecture decisions](../adr/README.md) against the release build.
  Check the repository and release contents for stray temporary files and
  logs. Resolve the cask scope discrepancy below before publication.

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
  an update is due. Continue verifying digests and signatures for integrity.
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

## Required for 1.0: third-party tap formulae

Users must be able to explicitly enroll an arbitrary third-party tap and
manage its compatible Apple Silicon formulae without IrnBru shipping a new
catalog entry for each tap or release. Resolve bottles and vendor archives
from pinned tap revisions through the sandboxed Ruby DSL. Core formulae
continue to resolve through JSON.

**Release check.** On a Mac without Homebrew installed, enroll a tap absent
from the shipped catalog. Install a qualified formula, verify its dependencies
and receipt, detect a newer tap revision, review and apply the upgrade, then
uninstall it. Exercise both general bottle selection and a vendor archive,
including a formula whose name also exists in core.

The [bottle survey](../Packages/tap-parser-survey-2026-11-23.tsv) and
[vendor archive survey](../Packages/tap-vendor-archive-survey.md) document
the initial cases.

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

The file-only milestone now has real-archive checks for a tap-local Ruby helper,
a multi-binary ZIP, supplied completion text and single-binary tarballs. The
Tart tap tests cover release digest and install-method parity with Homebrew,
outdated detection, a two-revision upgrade and uninstall. Tart 2.42.0 adds reviewed vendor execution for Bash, Zsh and Fish
completion generation. Each invocation is bound to the pinned release, runs
in a dedicated sandbox and writes its captured stdout to the reviewed path.
AppleSimulatorUtils exercises a reviewed tap bottle. General tap bottle selection and arbitrary tap enrollment remain open 1.0 release requirements. [Results and reproduction commands](../Packages/tap-vendor-archive-survey.md#tart-and-cirrus-labs)

### Deliverable: re-entrant daily DSL compatibility script

The Terraform increment provides [the agent entry point](../../Scripts/check-tap-dsl).
Run `Scripts/check-tap-dsl` on Apple Silicon. The checker uses an installed Homebrew when available. Otherwise it checks out the pinned Homebrew reference inside its state directory and prepares Homebrew’s checksummed portable Ruby there. A new run records upstream Homebrew HEAD and reports when the reference is due for review. It checks the shipped recipe and the pinned tip of the live tap.
`--suite all` also enumerates a pinned core checkout and compares metadata for
each formula. Unsupported calls are reported and counted. Core comparisons cover stable release metadata, including resource and patch declarations, dependency scopes, licensing, and bottle checksums. Tap comparisons also cover modeled installation operations. See the [measured popular tap coverage](../Packages/popular-taps.md) for release-level installation results. The shipped app and checker evaluate the DSL with the same signed Ruby runtime. The checker uses a separate pinned Homebrew checkout as its reference.

The command prints a replay ID. Use `--replay ID` for the saved report or
to resume an incomplete run, and add `--case tap/terraform` to re-evaluate
one case. State lives under `Build/tap-dsl-checks` by default. Exit codes
are 0 for agreement, 1 for drift, unsupported input or a required source build, and 2 for incomplete
execution. Successful cases are checkpointed under an exclusive lock. The
reference interpreter writes into a disposable directory under a separate
sandbox. The fixture compares the file contents and executable bits using
a stand-in archive member, without executing Terraform. The signed install
test exercises the real archive and package approval.

The daily agent invokes `Scripts/check-tap-dsl --suite all --jobs 8` and reports changes
from the previous run. Discovery, execution and comparison live in the script
so a developer can reproduce the same run locally. The completed report identifies
introduced, changed, resolved and removed cases against the previous completed
run of the same suite. An incomplete run cannot become the comparison baseline.

A core match covers the stable release declarations on the checked machine.
The core sweep does not invoke source installation. HEAD and livecheck blocks
are skipped, service blocks are recorded by presence, and formula tests are not
run. Post-install methods are reported by name. For supported declarative
post-install steps, the checker compares the operations, arguments and guards
with Homebrew. Production rejects those steps before entering the block.

- **Inputs and resume.** On a new run, resolve exact commits for Homebrew/brew,
  homebrew/core, the tap fixtures and IrnBru. Record the target macOS/architecture,
  Ruby and checker versions and comparison configuration in a manifest. Print
  the run ID and a replay command. Calling again after interruption resumes
  the same manifest, even if upstream moved overnight. Checkpoint completed
  cases atomically, retry incomplete cases, and coordinate overlapping callers.
  Replaying a completed run returns its report. A changed input creates a new
  run; a transient fetch failure leaves the check incomplete.
- **Upstream Ruby compatibility (planned).** On each daily run, pin the
  current Homebrew/brew commit and report changes since the shipped pin to
  the upstream `.rb` files the sandboxed formula runner loads. Exercise the
  runner against that candidate revision under the shipped sandbox policy.
  Run current, commit-pinned core and tap formulae through the shipped runner
  as well, and compare representative installs, including shell completions,
  with Homebrew at the candidate revision. Report changed file paths and a
  replay command for each failure so a maintainer can review the pin update.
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

### Measured core coverage

On 2026-12-03, the Apple Silicon checker compared all 8,757 formulae at
homebrew/core `7137c51ee581` with Homebrew `b8443ca5951c`.
Stable release metadata matched for 7,228. The DSL rejected
1,505 and 24 produced field-level differences.
Every case completed. The report records each differing field and the first
unsupported call or syntax error. These figures measure the core metadata
comparison. The [popular tap survey](../Packages/popular-taps.md) measures
installation and publication.

### Ruby runtime coverage

On the December 3 Apple Silicon sweep, 742 pinned core formulae encountered a
syntax error in the system Ruby. We repeated the metadata comparison for all
742 with Homebrew's portable Ruby 4.0.10 and the IrnBru DSL. The resolver ran under the same
deny-by-default profile with read access to that runtime and permission to
execute its interpreter. Of those recipes, 665 matched Homebrew and 77 reached
another unsupported feature. Four additional control recipes matched on both runtimes.
The Apple Silicon app bundles Ruby 4.0.10 and its standard library in a
Developer ID–signed helper bundle. The build verifies the portable Ruby archive
against the SHA-256 in `Native/bru/src/tap/ruby-pin.json`. The worker verifies
a private copy of the bundle against its compiled signing requirement before
launching Ruby in the formula sandbox. Updating Ruby requires reviewing the
archive pin, rebuilding the signed app and rerunning the compatibility checker.
Install the signed app before running `Scripts/check-tap-dsl --suite all`.
The manifest records the interpreter version, archive digest and signing identity.

On December 4 the bundled runtime matched Homebrew for 7,917 of 8,757 core
formulae at `7e25ba55f330`. All 7,228 previous matches still matched, and 689
previously unsupported formulae matched for the first time. The remaining 814
were unsupported and 26 had metadata differences. No case reported a Ruby
syntax error. Across core and taps, run `41405c5f230a280579a2` completed all
8,813 comparisons with 7,969 matches, 817 unsupported cases, 26 differences
and one source build.

Platform block support subsequently brought the same pinned core metadata comparison to 8,079 matches, 652 unsupported and 26 differences. The [DSL gap breakdown](../Packages/core-dsl-gaps.md) groups all 814 original rejections and records the comparison.

## Outside the scope of IrnBru

General cask management was scoped to a separate tool called `cask`. IrnBru
already installs [certain binary casks](../Packages/package-compatibility.md#binary-casks).
Before release, settle which casks 1.0 supports and use the same description
in onboarding and the public docs.

## Deferred

Defer remote Mac/iPhone approvals, general execution-control expansion, service
management, source builds, and cleanup of inactive
generations for packages that remain installed. Keep automatic Homebrew update
policy and same-version rebuild discovery deferred. Cache protection for npm
and npx remains a [separate proposal](../Archive/ADRs/0006-protected-npm-cache.md).

Profile installs and upgrades with already-installed dependencies. Measure elapsed
time, inventory scans and bytes hashed during review, sealing, activation and
recovery. Use those measurements to eliminate repeated reads of the same
protected files within a transaction while preserving approval invalidation,
tamper detection and independent verification after a crash.

## Deferred: package provenance verification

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

## Node compatibility

Verify native-addon builds against the installed Node. See the
[Node preparation ADR](../Archive/ADRs/0038-reviewed-node-preparation.md) for the
runtime paths and ABI covered by this check.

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

## Homebrew post-install hooks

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
