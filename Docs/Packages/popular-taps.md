# Popular third-party tap formulae on Apple Silicon

Homebrew reported 365 days of explicit formula installation attempts for the period December 3, 2025 through December 3, 2026. We summed option variants for each tap-qualified name, excluded the `homebrew/` namespace, sorted by event count, and selected the first 20. Counts include upgrades and reinstalls across reporting platforms. Three historical names now point to other recipes. Their counts stay with the name in the analytics report. [Homebrew install-on-request data](https://formulae.brew.sh/api/analytics/install-on-request/365d.json) · [Event definitions](https://formulae.brew.sh/docs/api/)

## Current coverage

The fixed install benchmark excludes commands supplied by Isotopes. This takes
Supabase out of the denominator and brings in sag, the next formula in the
original ranking. Memo stays in the twenty. Additional popular formulae are
reported separately.

**20 of the fixed 20** passed worker preparation and Swift store publication on
Apple Silicon with full Xcode. Seventeen also passed through the generic Homebrew
runner, including OpenCode, OpenCode v2, Terraform, AppleSimulatorUtils, helm-docs, gogcli,
Flux, idb-companion, mirrord, notesmd-cli, DDEV, remindctl, goplaces, imsg,
gifgrep, sag and Memo. The normal CLI selects an enrolled release for Terraform,
as it does for Bun, OMP and Stripe. The five additional generic installs below
bring the independently verified generic total to **22**.

OpenCode v2 2.4.5 passed publication in a separate prefix. On the host, which
already had the original OpenCode installed, the helper rejected v2 at preflight
because the formula declares a conflict. We verified both directions in the
review tests. The runner also handles the current imsg and remindctl formulae
without their former package-specific entries.

On December 4 the production preparation and publication paths installed
mirrord 3.294.0, imsg 0.21.1, sag 0.4.6 and wacli 0.26.1 through the signed
helper. All four public commands reported their expected versions under
`/opt/bru/bin`. The imsg launcher resolves its private executable through the
formula’s stable opt path. Mirrord’s 414,047,184-byte executable fits the
400 MiB per-file ceiling. The compressed download and expanded archive limits
still apply.

Outside the fixed twenty, wacli, Azure kubelogin, Databricks, bbrew and
gentle-ai all passed generic preparation, sealing, command publication and
removal in disposable prefixes on Apple Silicon. The worker consumed the
upstream Ruby formula for each one. The historical wacli name resolves to its
current openclaw tap. During this wider sweep, xcparse stopped on a build
requirement, the historical Mole name failed discovery, and the three bats
libraries stopped at a GitHub source archive redirect.

### Memo and Homebrew parity

Homebrew 7.0.19 installed Memo 0.7.0 in a fresh macOS 26.4 guest from tap
revision `23093c9a99b500ddc71305e928417c8697841128`. Both `brew test
antoniorodr/memo/memo` and `memo --help` succeeded. Homebrew installs the four
declared resources, then the main project, with pip’s `--no-deps`. An independent
`pip check` confirmed that the release metadata requires a newer Mistune and
declares urllib3, which the formula omits. These findings concern the tap’s
dependency metadata. The parity target is the environment the formula builds.
[Homebrew virtualenv installation](https://github.com/Homebrew/brew/blob/b8443ca5951c6e793802490f83ebfab3c45aa338/Library/Homebrew/language/python.rb)
· [Memo formula](https://github.com/antoniorodr/homebrew-memo/blob/23093c9a99b500ddc71305e928417c8697841128/Formula/memo.rb)

On December 5 the generic worker prepared Memo 0.7.0 and its eight core
dependencies. Store review, sealing, publication and removal passed in a disposable
prefix. The signed build runtime includes CPython 3.13.18 and checksum-pinned
PEP 517 build tools. Each backend runs offline under Seatbelt. Homebrew selects
the resources in Ruby, and Python installs their wheels in order before building
the main application. This path supports Python 3.13 source tarballs that produce
pure Python wheels using the bundled backends. Unsupported build requirements
stop the install.

In a fresh Homebrew reference installation, the published command, the five
distribution versions, their entry points and all 103 installed payload files
matched IrnBru’s prepared keg. The prepared command also matched Homebrew for
`--version`, `--help`, `notes --help` and `rem --help` in a disposable guest.
The signed host installer stopped at publication because an existing SQLite
3.54.1 keg had a different bottle digest. Same-version protection preserved it.

The independent DSL comparison for the fixed cohort is replayable with
`Scripts/check-tap-dsl --replay b9c3dfb7b745eeea87f2`. It recorded 18 matches,
one build (Memo) and one unsupported call (sag’s `skip_clean`). The production
Homebrew runner executes sag successfully.

## Earlier enrolled-release baseline

IrnBru supports 18 of these 20 requests on Apple Silicon, accounting for 3,010,711 of the cohort’s 3,217,726 reported installation attempts (93.6%). Seventeen resolve to reviewed tap releases, including Terraform. The qualified Supabase request selects the existing managed Supabase Isotope. The three historical names resolve to their current recipes. The checker matches Homebrew on 19 recipes, including mirrord, whose executable exceeds the publication limit. Both interpreters identify the twentieth recipe, Memo, as a Python source build.

On December 4 we repeated the install tests using the app’s signed Ruby 4.0.10.
All 37 enrolled tap releases passed preparation, store review, publication and
removal in disposable prefixes. A fresh `norwoodj/tap/helm-docs` install also
passed the normal helper approval and published version 1.14.2 under `/opt/bru`.

Fifteen new tap releases went through worker preparation and the Swift store’s review, sealing, public-link creation and removal in disposable prefixes. OpenCode and OpenCode V2 were tested in separate transactions because they publish the same command. DDEV and OpenCode resolve their core dependencies through the existing catalog. AppleSimulatorUtils uses its checksummed bottle. IDB requires the selected Xcode to meet the formula’s runtime requirement and keeps its resource tree alongside its executables.

Bun and Flux generate completions in the reviewed subprocess sandbox. Homebrew also creates a `bunx` link as a side effect. IrnBru installs its relative equivalent from the signed manifest. Stripe generates a 4,948,523-byte Bash completion, above the runtime runner’s 2 MiB limit. Its reviewed release contains compressed, digest-pinned completion resources generated from the exact vendor binary. The integration comparison runs the real Homebrew install for all three packages and checks every regular file, executable bit and symlink destination.

OMP 19.4.2 installs a checksum-pinned raw executable. Its completion generator extracts a native addon at startup. We generated its three completion files in an offline disposable macOS guest and bundled them with the signed release manifest. An independent Homebrew installation in a fresh guest produced the same four files and executable bits. Flux’s live executable and three published completions under `/opt/bru` also match the Homebrew output.

Outside this cohort, seven Cirrus Labs releases passed publication and comparison with Homebrew: `chacha`, `cirrus`, `gitlab-tart-executor`, `mtell`, `omni-cache`, `setup-info-generator`, and `otelcol-contrib`. Requesting the GitLab executor resolves Tart and its Softnet dependency transitively.

Requesting `aws/tap/eksdemo` installs its three supplied completions and resolves `weaveworks/tap/eksctl`, `aws-iam-authenticator`, and `kubernetes-cli`. The EKS CLI uses `Utils.popen_read` to capture Bash and Zsh completions. The installer invokes the pinned executable directly with the literal arguments and no `SHELL` override. Both files matched Homebrew in a disconnected macOS guest. The three completion invocations for `hashicorp/tap/enos` try to resolve a local gRPC listener. Its signed resources contain the completions generated offline. Requesting Enos resolves its Terraform dependency.

| Remaining request in the earlier baseline | Reason |
|---|---|
| `metalbear-co/mirrord/mirrord` | The recipe matches. Its 414,047,184-byte executable exceeds the 384 MiB maximum for a published file. |
| `antoniorodr/memo/memo` | The formula creates a Python virtual environment and installs source resources through the build backend. The release requires Mistune ≥3.3.3 and urllib3 ≥2.8.0. The formula pins Mistune 3.2.0 and omits urllib3. [Release dependencies](https://github.com/antoniorodr/memo/blob/v0.7.0/pyproject.toml) |

## Generic Homebrew runner survey

On December 4, 2026, the signed worker at IrnBru revision `e82c7ea` prepared
**1 of the 20** through the generic `formula.owner.tap.name` path. Each request
used a fresh output directory and live tap resolution. Terraform 1.17.3 also
passed store review, sealing and publication in a disposable prefix, and its
executable reported `darwin_arm64`. The managed Supabase route, historical
aliases and package-specific tap entries were bypassed for this survey.

| First result from the live worker | Count | Current recipe names |
|---|---:|---|
| Prepared | 1 | terraform |
| Archive URL rejected by ZIP-only policy | 7 | helm-docs, gogcli, goplaces, gifgrep, supabase, flux, omp (raw executable) |
| Formula at tap root missed by lookup under `Formula/` | 5 | opencode, opencode-v2, mirrord, stripe, notesmd-cli |
| Dependency or platform requirement rejected | 4 | memo, ddev, imsg, remindctl |
| GitHub repository lookup returned HTTP 301 | 2 | idb-companion, applesimutils |
| Release asset download returned HTTP 302 | 1 | bun |

We also replayed the twenty sources from checker snapshot
`696e1b2f43c9c2b2a787` through the installed CLI to distinguish discovery
failures from formula restrictions. Both OpenCode recipes then stopped on
dependencies. Stripe encountered a UTF-8 decoding error. Three ZIP recipes
(Terraform, Bun and mirrord) reached local archive checksum verification.

To isolate archive handling, we downloaded six arm64 GitHub release tarballs,
checked each SHA-256 against the sandboxed formula resolution, and staged regular
archive files in private directories. The same Homebrew bootstrap and install
sandbox ran all six unmodified install methods with subprocesses disabled.

| Result in the private keg | Additional production requirement |
|---|---|
| `bin/helm-docs`, `bin/goplaces`, `bin/gifgrep` | Bounded GitHub release-asset redirects and regular-file tar.gz extraction, including leading `./` |
| `bin/notesmd-cli` | Also discover the formula at the root of the pinned tap commit |
| `bin/gog` | Review and reserve a command whose name differs from the formula's |
| `bin/supabase` | Existing managed Supabase owns the public command |

These six results cover the install method only. The experimental fetch and
unpack happened outside the shipping worker. Generic vendor tarball delivery
would immediately target three additional installs with the existing publication
rules. Flux would still require executable-generated completions.

### After generic release redirects and tar.gz support

At revision `edcd544`, the signed generic worker prepared **6/20** current
recipes. **4/20 passed review, sealing and publication** in disposable prefixes.
The three tarball releases used upstream formulae and the
`homebrew-formula-v1` receipt. Their signed package-specific entries and
bundled Ruby formulae have been removed.

| Published generic recipe | Verified version |
|---|---|
| `hashicorp/tap/terraform` | 1.17.3 |
| `norwoodj/tap/helm-docs` | 1.14.2 |
| `openclaw/tap/goplaces` | 0.5.0 |
| `steipete/tap/gifgrep` | 0.4.6 |

The worker also prepared **gogcli** and **Supabase**, but their manifests failed
publication review. Gogcli supplies `bin/gog`, and Supabase's public command
is reserved for the managed package. The other fourteen stopped during preparation:

| First failure | Recipes |
|---|---|
| Formula stored at the tap root | opencode, opencode-v2, mirrord, stripe, notesmd-cli |
| Dependency or platform requirement | memo, ddev, imsg, remindctl |
| Repository lookup redirects | idb-companion, applesimutils |
| Raw executable download | omp |
| Nested ZIP directory | bun |
| Subprocess for completion generation | flux |

Only official GitHub release-download URLs may redirect, once, to the HTTPS
release asset host. The worker pins public addresses for each request and checks
the archive against the approved checksum before extraction. Tar inputs allow
flat regular files with an optional leading `./`. The existing file, member
count and expanded-size limits also apply to tarballs.

### After root-level formula discovery

At revision `969f76d`, generic preparation succeeded for **7/20**, and **5/20**
passed review, sealing and publication in disposable prefixes. The five were
Terraform, helm-docs, goplaces, gifgrep and notesmd-cli. Gogcli and Supabase
again reached preparation and failed publication review.

The live command `bru install yakitrak/yakitrak/notesmd-cli` installed 0.3.9
from root-level `notesmd-cli.rb` at tap commit
`9d2ba45929571f10c018030fcfeefd3cd1258f9b`. The helper published a
`homebrew-formula-v1` receipt, the public executable matched its SHA-256, and
`/opt/bru/bin/notesmd-cli --version` reported `v0.3.9`.

All five formerly missed root-level recipes were discovered. Both OpenCode
recipes now stop at their ripgrep dependency. Mirrord reaches the 384 MiB
per-file limit. Stripe stops while Ruby decodes UTF-8 input as US-ASCII.
Only a 404 for `Formula/<name>.rb` triggers the root lookup, and both URLs
use the same resolved commit.

### After core runtime dependency support

At revision `6eb70d6`, the signed generic worker prepared **9/20** formulae.
**6/20** passed review, sealing and publication in disposable prefixes. They were
OpenCode, Terraform, helm-docs, goplaces, gifgrep and notesmd-cli.

The live `bru install anomalyco/tap/opencode` transaction used tap commit
`a1f125b58a7b23c884ba42c12a541ce81d710fdd`. The helper published OpenCode
1.19.6 and upgraded the core ripgrep bottle from 15.2.0 to 16.0.0. Both public
executables reported their expected versions and matched their protected
receipts. The fresh-prefix run prepared pcre2 10.49, ripgrep 16.0.0 and
OpenCode in dependency order. A separate sandbox probe declared ripgrep and
received EPERM when it tried to read its installed executable.

DDEV now prepares with its core mkcert dependency but publishes an additional
command, `ddev-hostname`, outside the generic output policy. Gogcli and Supabase
also still stop at publication review. The OpenCode V2 formula reaches its
conflict declaration, and Memo reaches its source resources.

### After companion command publication

The signed generic worker prepared **9/20** recipes. **7/20** passed review,
sealing and publication in disposable prefixes. DDEV joined Terraform, helm-docs,
goplaces, gifgrep, notesmd-cli and OpenCode. Gogcli still supplies a differently
named primary command. Supabase's command is reserved for the managed package.

The live install of `ddev/ddev/ddev` used tap commit
`f1915fd1dad6fbc3835f62f7eb71f54f893de354` and the core mkcert 1.4.4 bottle.
After preparation, the helper presented a second approval listing
`/opt/bru/bin/ddev` and `/opt/bru/bin/ddev-hostname`. Both paths were absent
while that approval was pending. After publication, both commands reported
v1.25.6 and matched their protected receipt hashes. The Bash, Zsh and Fish
completions preserved their contents and were published without executable bits.

This policy allows a primary command matching the formula name and companions
starting with that name followed by a hyphen, up to 16 commands total. Each must
be a regular executable. Approval for a multi-command install binds the complete
prepared manifests, destinations and installation state.

### After review of differently named commands

At IrnBru revision `166add3`, the generic runner prepared **9/20** and published
**8/20** in disposable prefixes, up from 7/20. Gogcli joined DDEV, gifgrep,
goplaces, helm-docs, notesmd-cli, OpenCode and Terraform. Supabase prepared
successfully. Its public command remains reserved for the managed package.

The live `bru install openclaw/tap/gogcli` ran the formula from tap commit
`cf0057f4cfc0e168f170ce8992d7dbbef77b83c7`. The helper showed the formula
and its staged public command, `/opt/bru/bin/gog`, together in the publication
review. That path was absent while approval was pending. After approval it
resolved to the root-owned executable in the 0.48.2 generation, matched the
SHA-256 in its protected receipt, and reported `v0.48.2`.

### After reviewed completion calls

The signed generic worker prepared **10/20** and published **9/20** in
disposable prefixes. Flux gained one in each column. All eight previously
published formulae passed again. Supabase prepared successfully and its
public command remained reserved for the managed package.

The live install of `fluxcd/tap/flux` ran Homebrew’s formula from commit
`1b009eef1143599662739a19c82dea2060322157`. The helper disclosed the
completion invocations before download. The worker ran each requested
`flux completion <shell>` with `SHELL` set to the same shell, using a private
copy of the executable from the checksummed archive. Each child had the existing
completion sandbox’s 10-second CPU and 2 MiB output limits. Homebrew’s Ruby
helper received the child’s stdout and wrote the corresponding completion file.

After the enrolled install was replaced, `/opt/bru/bin/flux --version` reported
2.10.1. A separate Homebrew install of the same formula produced identical
contents and executable bits for the CLI, the Bash completion (492,414 bytes),
the Zsh completion (7,695 bytes) and the Fish completion (9,509 bytes). All four
public files also matched the protected generic receipt.

### Direct Homebrew execution in a disposable VM

In the `survey-direct-exec` worker, Homebrew runs the verified executable with
the arguments and environment selected by its own shell completion helper.
Seatbelt permits execution of the private archive snapshot. The staged copy
must match it. Homebrew’s `popen` forks and puts the child in a process group.
The experiment uses a disposable macOS VM and refuses privileged install jobs.

Flux 2.10.1 produced the same executable and all three completion files as
an independent Homebrew install of tap revision
`1b009eef1143599662739a19c82dea2060322157`. A rewritten formula requested
`--version` through the completion helper and received `flux version 2.10.1`.
The probe also verified that the formula could not read a private file outside
staging, modify the vendor snapshot or execute a modified staged copy.

**10/20 prepared and 9/20 published** in disposable prefixes, the same cohort
as the reviewed completion runner. Supabase stopped at its reserved public
command. The other ten stopped before completion execution.

| First observed failure | Formulae |
|---|---|
| GitHub tap repository lookup returned HTTP 301 | applesimutils, idb-companion |
| Platform requirement requires review | imsg, remindctl |
| ZIP contains a directory entry | bun |
| Formula declares a conflict the resolver cannot represent | opencode-v2 |
| Formula declares source resources | memo |
| Raw executable download | omp |
| Formula metadata failed to encode as JSON under US-ASCII | stripe |
| Release response body could not be read in the guest | mirrord |

To repeat the direct run, build `bru-prepare` with Cargo feature
`survey-direct-exec`, place it under the survey app’s `Contents/MacOS` alongside
its signed `Contents/Helpers/FormulaRuby.app`, and run the worker in a fresh VM
with an empty output directory and store name `formula.fluxcd.tap.flux`.
The additional argv and confinement checks are in
`Tests/Integration/test-direct-formula-completions.sh`.

### Bun in the direct execution survey

Bun 1.4.5’s arm64 ZIP contains a directory and one regular executable,
`bun-darwin-aarch64/bun`. The worker stages a single enclosing directory’s
contents at the build root. The existing member-count and expanded-size limits
apply, and the extractor rejects nested paths, multiple roots and ZIP symlinks.

The first direct run prepared Bun and all three completions, but comparison
with Homebrew found a missing `bin/bunx`. Bun’s completion generator had tried
to create that alias beside the running executable. Seatbelt denied the write,
and Bun still exited successfully. The survey now permits symlink creation
beside the read-only vendor snapshot. The worker accepts an alias only when
it points to the verified executable and the staged executable matches that
digest. It emits a relative sibling link and includes both public command
paths in publication review.

A fresh generic run of `oven-sh/bun/bun` at tap commit
`4225f9924d9c92085e77034362f3b7216b56760d` passed sealing and publication
in a disposable prefix. The executable and all three completion files matched
Homebrew byte for byte and in executable bits. Both installs resolved `bunx`
to `bun`.

The top 20 reached **11/20 prepared and 10/20 published**, up one in each
column. OpenCode passed on retry after a release transfer failed. Supabase
prepared and stopped at its reserved command. Mirrord’s release transfer
failed in the guest. The other first failures were the same as in the
preceding survey.

### Moved GitHub taps

Both historical names loaded their formula code with the generic runner.
The resolver followed one HTTP 301 to the same commit lookup under a numeric
GitHub repository ID. It fetched the formula using the canonical repository
and SHA from the commit response. Both runs then reached the resolver’s
platform-requirement check.

| Requested formula | Pinned source | First unsupported declaration |
|---|---|---|
| `facebook/fb/idb-companion` | [meta/homebrew-fb](https://github.com/meta/homebrew-fb/blob/ab35cebf62ec5983606c674bf2bc7158e9aea7d9/idb-companion.rb) | Runtime macOS 15 or later and Xcode 26.0 or later |
| `wix/brew/applesimutils` | [wix-incubator/homebrew-brew](https://github.com/wix-incubator/homebrew-brew/blob/8f636f84541e08e850f455d7cffdfbd7ba305d3f/Formula/applesimutils.rb) | Build-time Xcode 8.0 or later; the generic runner stopped before selecting a bottle |

The top-20 rerun prepared 11 formulae and published 10 into disposable
prefixes, matching the previous run. Five tap lookups succeeded on retry
after HTTP 403 responses. OpenCode also succeeded on a second download.
Mirrord stopped during its release transfer. Four formulae now reach the
platform-requirement check, including these two, `imsg` and `remindctl`.

### Tap bottles and build-only requirements

For a generic tap install, the bundled Homebrew runtime selects a compatible
bottle for the current ARM Mac, including bottles built on an older macOS.
Only a selected bottle skips declarations tagged solely `:build`. Source
installs retain the build requirement check. Both paths stop on unsupported
runtime requirements. The worker verifies the selected archive’s SHA-256
and pours its keg without calling the formula’s source `install` method.

The file-only pour accepts regular files from the selected formula and
version directory. It ignores archive timestamps and macOS provenance
metadata, rejects nonempty resource forks, and checks for unresolved Homebrew
prefixes before publication. The existing helper reviews the public commands.

The signed app installed `wix/brew/applesimutils` 0.9.12 from commit
`8f636f84541e08e850f455d7cffdfbd7ba305d3f` without a package-specific
entry. Its public executable under `/opt/bru/bin` matched the ARM64 Big Sur
bottle member byte for byte and passed both `--version` and `--help`.
The top 20 reached **12/20 prepared and 11/20 published** in disposable
prefixes. AppleSimUtils accounted for both gains. Supabase prepared but its
public command is reserved. The runtime requirement check still stopped
`idb-companion`, `imsg`, and `remindctl`.

### Runtime requirements and private command trees

The signed app installed `facebook/fb/idb-companion` 1.7.8 on macOS 27.2.1
with selected Xcode 27.2 using the generic runner and tap commit
`ab35cebf62ec5983606c674bf2bc7158e9aea7d9`. The formula requires macOS
15 or later and full Xcode 26.0 or later. Ruby evaluated its install in
the sandbox. The helper reviewed `/opt/bru/bin/idb_companion` and
`/opt/bru/bin/idb-repl`. Both links resolved into the private keg’s
`libexec` directory, both version commands passed, and all 32 private files
matched the release in content and executable bits.

On the same macOS 26.4 survey VM, the top 20 reached **13/20 prepared and
12/20 published**, up one each from the bottle run. The VM has Command Line
Tools only, so it correctly rejected idb-companion at the Xcode requirement.
The gain on that machine was `remindctl`. The `imsg` formula also passed
its platform check and stopped at its nested ZIP layout. Supabase’s reserved
public command remained the only publication failure.

## Initial survey

The Apple Silicon checker matched Homebrew on **7 of 20**, found a missing version on **3**, and rejected **10**. A match compares the modeled metadata, file operations and completion invocations using fixture archive members. Production enrollment also requires checking the actual release, publishing it and exercising the public command. The last column identifies the first rejection and material install operations visible in the pinned recipe.

| Rank | Reported tap formula | Requested installs | DSL | Finding |
|---:|---|---:|---|---|
| 1 | [anomalyco/tap/opencode](https://github.com/anomalyco/homebrew-tap/blob/fbb50f90e5ace1939b280c826d8791ed4bdce56d/opencode.rb) | 688,009 | Match | Verified the 1.19.6 arm64 release ZIP against the formula checksum. Its sole member is the executable `opencode`. |
| 2 | [hashicorp/tap/terraform](https://github.com/hashicorp/homebrew-tap/blob/2ff7b5689710d69253c25f3a8d81abf68e37ec7f/Formula/terraform.rb) | 303,932 | Match | Already enrolled. Copies Terraform and writes three static completions. |
| 3 | [wix/brew/applesimutils](https://github.com/wix/homebrew-brew/blob/8f636f84541e08e850f455d7cffdfbd7ba305d3f/Formula/applesimutils.rb) | 205,662 | Unsupported | Rejects `head`; the stable install invokes an upstream build script. |
| 4 | [norwoodj/tap/helm-docs](https://github.com/norwoodj/homebrew-tap/blob/7acbc60c7124d52ac872c8e0bfb10e2cd9737dc9/Formula/helm-docs.rb) | 199,865 | Match | Copies one executable from a vendor tarball. |
| 5 | [steipete/tap/gogcli](https://github.com/openclaw/homebrew-tap/blob/cf0057f4cfc0e168f170ce8992d7dbbef77b83c7/Formula/gogcli.rb) | 170,109 | Match | Current recipe: `openclaw/tap/gogcli`. Copies the executable named `gog`. The verified arm64 archive contains `./gog`. |
| 6 | [supabase/tap/supabase](https://github.com/supabase/homebrew-tap/blob/9b4161b1ad72ba478de4e3c67ae8e51af18c0529/Formula/supabase.rb) | 159,246 | Match | Copies one executable. IrnBru already manages the public Supabase command as an Isotope. |
| 7 | [fluxcd/tap/flux](https://github.com/fluxcd/homebrew-tap/blob/1b009eef1143599662739a19c82dea2060322157/Formula/flux.rb) | 147,933 | Match | Copies one executable and uses the same `completion <shell>` helper shape as Orchard. |
| 8 | [facebook/fb/idb-companion](https://github.com/facebook/homebrew-fb/blob/ab35cebf62ec5983606c674bf2bc7158e9aea7d9/idb-companion.rb) | 146,643 | Unsupported | Rejects the Xcode requirement. The install preserves a private resource tree and links executables. |
| 9 | [oven-sh/bun/bun](https://github.com/oven-sh/homebrew-bun/blob/4225f9924d9c92085e77034362f3b7216b56760d/Formula/bun.rb) | 134,701 | Unsupported | Rejects `livecheck`. Installation also sets `BUN_INSTALL` and requests `completions` (plural). |
| 10 | [can1357/tap/omp](https://github.com/can1357/homebrew-tap/blob/040fc67ee480f2e57ec306f6d4a6339ed273e31b/Formula/omp.rb) | 119,305 | Unsupported | Rejects the `using: :nounzip` download option. The formula also selects a glob, sets the mode and generates completions with an explicit environment. |
| 11 | [metalbear-co/mirrord/mirrord](https://github.com/metalbear-co/homebrew-mirrord/blob/314713a4e7e242ac6e1eb51386f53c843783c0d9/mirrord.rb) | 106,800 | Unsupported | Rejects `version_scheme`; the install itself copies one executable. |
| 12 | [stripe/stripe-cli/stripe](https://github.com/stripe/homebrew-stripe-cli/blob/0f5d2fbd601790b5118530f378b4cc4b6bdfd4b0/stripe.rb) | 105,244 | Unsupported | Rejects the archive glob. The three shell invocations write files which the formula then installs. |
| 13 | [yakitrak/yakitrak/obsidian-cli](https://github.com/yakitrak/homebrew-yakitrak/blob/9d2ba45929571f10c018030fcfeefd3cd1258f9b/notesmd-cli.rb) | 103,984 | Drift | Current recipe: `yakitrak/yakitrak/notesmd-cli`. Installed file matches. Homebrew infers version 0.3.9; IrnBru returns no version. |
| 14 | [anomalyco/tap/opencode-v2](https://github.com/anomalyco/homebrew-tap/blob/fbb50f90e5ace1939b280c826d8791ed4bdce56d/opencode-v2.rb) | 102,416 | Unsupported | Rejects the reason supplied to `conflicts_with`. The public executable is also named `opencode`. |
| 15 | [antoniorodr/memo/memo](https://github.com/antoniorodr/homebrew-memo/blob/23093c9a99b500ddc71305e928417c8697841128/Formula/memo.rb) | 100,215 | Unsupported | Requires the Homebrew Python virtualenv DSL and installation with resources. |
| 16 | [ddev/ddev/ddev](https://github.com/ddev/homebrew-ddev/blob/f1915fd1dad6fbc3835f62f7eb71f54f893de354/Formula/ddev.rb) | 92,176 | Unsupported | Rejects `head`. The stable branch copies two executables and three supplied completion files. |
| 17 | [steipete/tap/remindctl](https://github.com/steipete/homebrew-tap/blob/0a20ac71d59cebdb9f6198ffce8dea9bce449356/Formula/remindctl.rb) | 86,452 | Drift | Installed file matches. Homebrew infers version 0.3.9; IrnBru returns no version. |
| 18 | [steipete/tap/goplaces](https://github.com/openclaw/homebrew-tap/blob/cf0057f4cfc0e168f170ce8992d7dbbef77b83c7/Formula/goplaces.rb) | 82,394 | Drift | Current recipe: `openclaw/tap/goplaces`. Installed file matches. Homebrew infers version 0.5.0; IrnBru returns no version. |
| 19 | [steipete/tap/imsg](https://github.com/steipete/homebrew-tap/blob/0a20ac71d59cebdb9f6198ffce8dea9bce449356/Formula/imsg.rb) | 82,056 | Unsupported | Rejects `preserve_rpath`. The install conditionally selects a helper dylib and bundles, then writes a launcher. |
| 20 | [steipete/tap/gifgrep](https://github.com/steipete/homebrew-tap/blob/0a20ac71d59cebdb9f6198ffce8dea9bce449356/Formula/gifgrep.rb) | 80,584 | Match | Copies one executable from a vendor tarball. |

The original survey follows the upstream migration records. [Steipete migrations](https://github.com/steipete/homebrew-tap/blob/0a20ac71d59cebdb9f6198ffce8dea9bce449356/tap_migrations.json) · [Yakitrak migrations](https://github.com/yakitrak/homebrew-yakitrak/blob/9d2ba45929571f10c018030fcfeefd3cd1258f9b/tap_migrations.json)

Run `Scripts/check-tap-dsl --suite popular` on Apple Silicon. A private pinned Homebrew checkout supplies the reference when Homebrew is absent. The suite tracks this fixed cohort against current upstream revisions and prints a replay command for each pinned run. The daily `all` suite includes it. Expected unsupported or divergent recipes produce exit status 1; an incomplete comparison produces 2.
