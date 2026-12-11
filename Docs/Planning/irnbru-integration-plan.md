# IrnBru integration plan

Remaining work as of December 4, 2026.

## Version 1.x — anonymous tap install measurements

Offer opt-in reporting for public tap installs. Record the final download bytes,
staged bytes, entry count, and build duration with the public formula revision,
artifact digest, architecture and install method. Aggregate observations by artifact
and serve a small cacheable summary for the initial approval. Label historical
estimates and their sample counts. Omit local paths, usernames, URLs, logs and
persistent device identifiers. Skip missing estimates when the cache is unavailable.

## Version 1.x approval window polish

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
- [ ] When IrnBru verifies a launcher by its enrolled `/opt/bru` path, name the
  executable and explain that a process running as root can replace it. Show
  the usual signed-launcher presentation when IrnBru verifies the vendor
  signature of a launcher in the same directory.
- [ ] Queue a burst of GitHub CLI approvals and approve them in succession.
  Record the request count, click-to-dismiss times, and app and helper CPU use
  during the burst and after the queue drains. Check that the next card accepts
  input promptly and CPU use returns to baseline.

## Remaining local product work

1. Complete the accessibility and display checks in the [UI validation record](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/Validation/polish-validation-2026-11-11.md).
2. Finish the [release regression pass](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/Validation/local-product-regression-2026-11-11.md):
   dedicated VoiceOver testing, logout/login, real AWS STS/MFA, a clean Mac and
   longer energy profiling. Exercise a live Homebrew upgrade that changes a
   dependency and record the cancellation result.
3. Decide release packaging and rollout after the local product passes. Existing
   AV4 user migration remains separately scoped and must preserve credentials
   and policies.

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

- [ ] Build, sign, notarize, and publish two increasing 0.x releases with
  [the local publisher](../../Scripts/publish.sh). Verify update discovery
  from **Check for Updates…** and from the menu-bar helper's scheduled check.
- [ ] Rehearse the [manual DMG update](../../README.md#getting-started) with two
  signed builds and confirm the updated app and helper work together. The
  GitHub release page carries the release notes. **Upgrade All** handles
  package and managed-tool updates. On December 9, two locally signed app builds
  (1.0.0 and 1.0.1) passed replacement in a macOS 27.2 Tart clone with an enabled
  installer. Both builds brought up the menu helper, passed the installer probe,
  and ran `bru list`. The re-signed CLI kept its installed inode. Repeat with
  the notarized DMGs from GitHub.
- [ ] Review the public README, onboarding copy, compatibility guide, and
  [1.0 architecture decisions](../adr/README.md) against the release build.
  Check the repository and release contents for stray temporary files and
  logs.

## Release gate for launcher and helper versions

- [ ] Give each IrnBru-managed component its own monotonically increasing
  internal version, independent of the app release and any upstream tool
  version. This includes the AWS credential launcher (`IrnBruAWS`, installed
  as `aws`), the separate `bru` CLI, and each shipped helper. Record component
  versions in the release catalog.
- [ ] Ship version-based update decisions from the first public release.
  AWS CLI package updates follow the upstream AWS CLI version. Helper setup
  refreshes the bundled launcher if managed AWS CLI is already installed.
  Continue verifying digests and signatures for integrity.
- [x] Compare each component's source, shared dependencies and build inputs
  with the previous published release. The GitHub workflow and
  `Scripts/publish.sh` name any component that needs a bump. The publisher
  repeats the check when finishing a draft.
- [ ] Verify that a newer AWS CLI version updates both the vendor CLI and its
  credential launcher. Rebuilding at the same AWS CLI version must leave the
  package current.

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
  Reconcile the worker and installer deadlines with the helper’s 13-hour
  request timeout. Verify what the caller sees if publication commits just as
  the reply times out.
- [ ] **Reused dependency size.** Install a small package whose existing
  dependencies take the resolved graph over 4 GiB. Distinguish bytes newly
  extracted or staged from installed bytes that only need verification.
- [ ] **Recovery journal size.** Exercise an upgrade whose new manifests fit
  the 256 MiB allowance but whose old and new receipts, base64 encoding and link
  map take the journal over 1 GiB. Review the journal format and when its size
  is checked. Verify that every committed journal can be replayed after a crash.
- [ ] **Running dependencies.** Start a process from a reused dependency after
  approval and before publication. Check that an unchanged generation can stay
  in use, and separately test the policy when its active generation will change.
- [ ] **Approval invalidation.** Change an unrelated package’s explicit-install
  status during preparation, then repeat with a conflicting destination link.
  Review whether the whole-inventory comparison is needed. Verify that changes
  to approved bottle contents, protected files or affected link ownership are
  still detected before activation.

## Third-party tap formulae

Qualified installs resolve a tap commit and stage its Homebrew formula using the signed Ruby runtime. The sandbox confines formula evaluation and install. The download worker verifies artifacts, and the helper reviews the staged commands and files before publication.

The daily agent runs `Scripts/check-tap-runner` on Apple Silicon against the fixed revisions and current tap heads. Each report records a replay command and the worker digest. See [the cohort and staged-file comparison](../Packages/popular-taps.md).

## Binary casks

IrnBru 1.0 supports eligible Homebrew binary casks alongside formulae. Use
`bru install codex` for a versioned, checksummed CLI archive whose declared
commands IrnBru links into `/opt/bru/bin`.
See the [binary-cask compatibility rules](../Packages/package-compatibility.md#binary-casks).

- [x] Verify app discovery, CLI install, upgrade and uninstall on a clean Mac.
  IrnBru rejected an ineligible cask and kept the installed Codex version active
  when it rejected an upgrade. [December 10 smoke test](../Packages/binary-cask-validation-2026-12-10.md)

## Deferred

Defer remote Mac/iPhone approvals, general execution-control expansion, service
management, source builds, and cleanup of inactive
generations for packages that remain installed. Keep automatic Homebrew update
policy and same-version rebuild discovery deferred. Cache protection for npm
and npx remains a [separate proposal](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/ADRs/0006-protected-npm-cache.md).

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
[historical Node preparation ADR](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/ADRs/0038-reviewed-node-preparation.md) for the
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

Implement package preparation and publish package-owned links through the signed
helper. Put actions involving running processes, existing data, credentials or
user-owned configuration in the install review, with who should act and when.
Review the exact recipe before replacing an upstream step with instructions.

| Package or dependency | Implement | Provide user instructions | Release check |
| --- | --- | --- | --- |
| GnuPG | | Restart your GnuPG agent after an upgrade. | Verified December 9, 2026. The agent survived GnuPG 2.5.24 → 2.5.24_1. After `gpgconf --kill gpg-agent`, the new agent signed and verified a message. Poppler and `pass` ran. The smoke check used a disposable prefix and GnuPG home. |
| PostgreSQL | Publish versioned directory entries and command links for PostgreSQL 17–19. | Initialize a new cluster as its intended owner in a writable directory. | Verified December 9, 2026. PostgreSQL 17.11_1 and 18.7 ran side by side in a disposable prefix. The suffixed v17 commands and versioned files switched to 17.12, which returned a row written before the upgrade. Uninstall removed the v17 links and preserved v18 and the user-owned cluster. |
| Ruby | Apply the conditional dylib ID change when the matching versioned Ruby library exists. | If an older, separately installed Bundler shadows the bundled version, remove the obsolete copy from the gem home you manage. | Verified December 9, 2026. Tests covered the dylib guard with and without a matching library. A gem installed under Ruby 4.0.9 still loaded under 4.0.10, and Bundler advanced from 4.0.23 to 4.1.0. CocoaPods and Fastlane ran from sealed kegs. Fastlane used the selected Ruby dylib and resolved its private link to the sealed Terminal Notifier app. |
| Redis | Apply `0755` to the staged modules and preserve it through sealing. | | Verified December 8, 2026. All four modules from the Redis 8.12.2 bottle loaded in a temporary server after sealing. RedisJSON passed a write and read check. |
| Bazel | Unpack the bundled executable when present and point the launcher at its selected OpenJDK dependency. | | Verified December 8, 2026. Bazel 9.3.3 ran from a sealed macOS keg and started its selected OpenJDK 21. A staging fixture covers the compressed executable. Bazel 7.7.3 and 8.9.0 passed sealed batch-mode version checks in separate prefixes on December 9. Both ship a default Bash completion at the same path. |
| GCC | Accept `configure_gcc_runtime` on macOS and relocate the runtime libraries shipped in the bottle. | | Verified December 8, 2026. GCC 16.2.0 compiled and ran C, C++, and Fortran programs from a sealed keg. The C++ and Fortran executables recorded the relocated IrnBru runtime paths. |
| PHP and Composer | Prepare shared PHP defaults, extension loading and the shipped PEAR registry. Relocate Composer’s PHAR with its member checksums intact. | Use a writable user PEAR configuration for extension installs and channel refreshes. | Verified December 8, 2026. PHP 8.6.0 loaded the shared INI layout in a temporary prefix and ran a script. Composer 2.11.3 installed and autoloaded `psr/log` 3.0.2 from a disposable project using the sealed PHP and Composer kegs. Sealed PHP 8.1–8.5 also loaded their versioned shared INI files and ran a PEAR configuration check on December 9. |
| LLVM and Zig | Stage Clang’s SDK configuration and preserve the keg’s link to shared `etc/clang`. | | Verified December 8, 2026. Sealed Clang 22.1.8 loaded its shared SDK configuration and sealed Zig 0.17.1 compiled and ran a C program with `zig cc`. |
| Older Python | Bootstrap pip, setuptools, and wheel from the bottled wheels and preserve venv activation script modes through sealing. | Use a virtual environment for project dependencies. | Verified December 8, 2026. Python 3.10.22 and 3.11.18 each created and reused a venv, installed `idna` 3.10 with pip, and imported it. The Python 3.11 runtime check mirrored its fixed framework paths in the temporary prefix. |
| D-Bus | Generate and reuse the Bru-owned `/opt/bru/etc/dbus-1/machine-id` during publication. | Start the session or system bus when needed. | Verified December 8, 2026. The ID survived reinstall and upgrade from D-Bus 1.16.2_1 to 1.16.4, and sealed QtDBus read it. Sealed Qt 6.12.1 ran `qmake` and rendered an SVG through its aggregate framework links. Sealed OpenCV 5.1.0_2 converted and round-tripped a PNG, and OpenVINO's private interpreter resolved to sealed Python 3.15.2. |
| GSettings and GIO | Compile the shared GSettings schemas and GIO module cache from sealed providers during publication. | | Verified December 9, 2026. A GLib consumer discovered the GNOME desktop schema and GnuTLS backend before and after upgrading GSettings Desktop Schemas 50.1 to 51.0 and GLib Networking 2.90.0 to 2.90.1. Both indexes refreshed, and removing GLib Networking removed its module cache. |
| GTK icon cache | Build the shared hicolor icon cache from sealed theme and application assets. | | Verified December 9, 2026. A GTK4 test app used the cache and found the icon in the sealed Baobab 49.1 keg, then found it in 50.0 after the cache refreshed. Removing Baobab removed its cache entries and preserved GTK's icons. |
| MIME and desktop indexes | Publish the shared MIME database and the desktop MIME association cache from sealed providers. | | Verified December 9, 2026. An XDG consumer resolved `.zip` to `application/zip` and found File Roller before and after upgrading shared-mime-info 2.4_1 to 2.5.1 and File Roller 44.7 to 44.8. Both indexes refreshed, and uninstalling each provider removed its own data. |
| DocBook and Texinfo | Publish the shared XML catalog and GNU Info directory from sealed providers. | Set `XML_CATALOG_FILES=/opt/bru/etc/xml/catalog` for XML tools that need the catalog. | Verified December 9, 2026. Sealed libxml2 resolved the DocBook DTD and stylesheet offline. Sealed GNU Info found the Texinfo manual and a compressed manual. The catalog and Info directory refreshed on DocBook 5.2_1 → 5.2.1 and Texinfo 7.3 → 7.3_1. |
| GdkPixbuf | Regenerate the shared loader cache from sealed loaders during publication. | | Verified December 9, 2026. A sealed GdkPixbuf consumer decoded an SVG before and after librsvg 2.63.3 → 2.63.4_1. The cache switched to the upgraded loader and dropped its SVG entry on uninstall. The default cache path also worked in the installed prefix. |
| GTK 3 input methods | Generate the shared input module cache from sealed GTK 3 modules and resolve the installed GTK 3 icon-cache tool alias. | | Verified December 9, 2026. The read-only cache included all eleven modules. A GTK 3 client discovered the shared cache at the default path and loaded the sealed Cedilla module. All eleven cache entries switched from 3.24.52 to 3.24.52_1 on upgrade. Uninstall removed the cache. |
| WebP GdkPixbuf loader | Include the sealed WebP module when generating the shared loader cache. | | Verified December 9, 2026. A GdkPixbuf consumer decoded a lossless WebP image through the shared cache. |
| Boring, OpenSearch, OpenSSH and OrientDB | Publish the shipped configuration and preserve OpenSearch’s private links to its runtime directories. | Restart your own Boring tunnels. Configure OpenSearch’s keystore and OrientDB’s credentials and paths. Create missing OpenSSH host keys as the administrator and check `sshd -t` before starting the service. | Verified December 9, 2026. Boring and OrientDB reported their versions from sealed kegs. The OpenSearch keystore command created a disposable keystore on demand. OpenSSH publication created no keys. A manual run created the missing keys, preserved them on a repeat run and passed `sshd -t`. |
| Planetiler | Point the launcher at its declared OpenJDK and let Planetiler use its per-user cache. | Optionally run `planetiler setup` to warm your cache. | Verified December 9, 2026. Planetiler 0.11.2 produced a PMTiles archive from the bundled Monaco example with an empty home cache and no AOT file. |
| MySQL, MariaDB, Percona, Cayley and Kafka | Publish package defaults, preserve existing shared configuration, and point the Kafka launcher at its selected OpenJDK. | Initialize each new store as its intended owner in writable directories. Surface Percona’s system-config warning. | Verified December 9, 2026. The five official bottles sealed and published, and a disposable store was initialized from each sealed package on demand. Switching from MySQL to MariaDB preserved the edited `my.cnf` and the existing data marker. |

### Formula pins and daily post-install checks

The December 9, 2026 audit covered 8,448 eligible Homebrew core formulae on
Apple Silicon macOS and traced rejected hooks through runtime dependencies.
Current preflight accepted 128 hook recipes and rejected 20. The rejections
also affect eight dependent formulae. The
[compatibility guide](../Packages/package-compatibility.md) records the
rejected operations and their installation behavior.

Pin each formula that needs custom post-install handling, including a reviewed
script exemption, to its reviewed formula revision and bottle digest for each
supported target. Apply the same pins when resolving direct installs, upgrades
and dependencies.

The [daily GitHub workflow](../../.github/workflows/core-post-install.yml)
checks the upstream Homebrew core catalog and attaches a JSON report.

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
