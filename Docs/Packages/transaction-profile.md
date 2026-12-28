# Install and upgrade with retained dependencies

An unchanged generation appeared twice in a transaction, as the previous
and the incoming receipt. Activation verified both copies, then journal
replay did so again. Comparing exact receipt bytes by package name lets
each locked pass verify that generation once. No verification result
survives a lock release, approval wait or journal commit. If the receipt
differs, both generations still get checked. Partial batches only defer a
check for a generation in the surviving plan.

## Results

Median elapsed milliseconds, before → after. Each total is the median of
the six per-run sums of review, seal and activate. Recovery is separate.
Every paired transaction was faster in these [raw trials](transaction-profile.csv).

| Batch | Review | Seal | Activate | Total | Less time | Recovery |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Install 2 | 18.5 → 19.5 | 18.4 → 18.8 | 66.6 → 34.9 | 103.5 → 73.2 | 29.2% | 33.6 → 17.4 |
| Upgrade 2 | 22.5 → 22.6 | 18.4 → 19.0 | 69.5 → 38.0 | 110.3 → 80.0 | 27.5% | 34.1 → 17.7 |
| Install 25 | 76.7 → 76.2 | 94.2 → 95.3 | 291.1 → 155.7 | 465.7 → 327.4 | 29.7% | 147.1 → 76.7 |
| Upgrade 25 | 127.5 → 125.8 | 96.9 → 96.5 | 348.0 → 192.4 | 574.5 → 412.3 | 28.2% | 164.9 → 82.8 |

Generation file bytes hashed by `treeDigest`, in MiB. This counts staged
copies and protected payload reads, excluding in-memory metadata hashes.
All scans of `installedBottles` occurred in review. Counts were identical
across trials and revisions for each operation. The scans remain in place
to detect changes around resolution, user approval and preparation.

| Batch | Scans | Review | Seal | Activate | Recovery |
| --- | ---: | ---: | ---: | ---: | ---: |
| Install 2 | 5 | 32 | 32.5 | 129 → 65 | 64.5 → 32.5 |
| Upgrade 2 | 4 | 32.5 | 32.5 | 130 → 66 | 65 → 33 |
| Install 25 | 5 | 128 | 134.25 | 524.5 → 268.5 | 262.25 → 134.25 |
| Upgrade 25 | 4 | 134.25 | 134.25 | 537 → 281 | 268.5 → 140.5 |

## What was measured

For [#38](https://github.com/irnbru-pm/irnbru/issues/38), compare
`4da52816` with `01f0427d` using the same
[Swift driver](../../Tests/Integration/TransactionProfile/main.swift) at
`b9373fe6`. An exploratory Tart clone identified duplicate reads. A fresh
clone of `golden-gate-base` ran the reported trials on macOS 27.2 (26B123),
arm64, four virtual CPUs and 8 GiB RAM. Both binaries were built in release
mode with Apple Swift 6.4.4. SHA-256 matched across the transfer.

Each run created a fresh, root-owned temporary store. Two clients shared one
32 MiB dependency. In a separate store, 25 clients shared four 32 MiB
dependencies. Seed installation and fixture construction were untimed.
Dependency staging files were deleted before the client install. Each
client installed a 256 KiB command at version 1 and upgraded it to different
bytes at version 2. Shared dependencies were identical across versions.

* **Review** starts before the install-only missing-package lookup. It
  includes the four inventory snapshots around resolution, approval and
  preparation, preflights, initial review, one-use approval consumption,
  prepared review and the preflight inside publication.
* **Seal** covers directory selection, sealing, and constructing the
  surviving plan up to entry into the activation lock.
* **Activate** includes the approved snapshot check, verification, durable
  journal, immediate replay and public link publication. The lock acquisition
  is counted in seal. Activation still reads retained files once before
  committing and once in the independent replay.
* **Recovery** is a separate trial outside the transaction total. The driver
  restores the actual encoded journal following completed publication, opens
  another store and acquires the lock to replay it. This models interruption
  before journal removal, without killing a process. The driver checks all
  public link targets, explicit intent and journal removal before and after
  replay, then checks inventory, dependencies and command contents.

The driver invokes production Swift resolution validation, approval, store
and publication code with synthetic local worker outputs. It excludes CLI,
XPC, UI wait, worker launch, network, archive extraction and package scripts.
These results describe the measured local work on a warm filesystem. They
do not predict end-to-end download times or workloads dominated by metadata,
many tiny files or cold storage.

## Reproduction

From the repository with the usual generated launcher pin available, run
the following. The clean baseline needs `GeneratedAWSLauncher.swift`
because its fallback protocol is private. Both builds used the same
ignored file from the existing app build. The builder instruments temporary
copies of the installation and C targets only.

```sh
tmp=$(mktemp -d)
for rev in 4da52816 01f0427d; do
    mkdir -p "$tmp/$rev/Tests/Integration"
    git archive "$rev" Sources/CProcessInfo Sources/IrnBruInstallation | tar -x -C "$tmp/$rev"
    cp Sources/IrnBruInstallation/GeneratedAWSLauncher.swift "$tmp/$rev/Sources/IrnBruInstallation/"
    cp -R Tests/Integration/TransactionProfile "$tmp/$rev/Tests/Integration/"
    python3 "$tmp/$rev/Tests/Integration/TransactionProfile/build.py" "$tmp/profile-$rev"
done
```

Copy both executables into the disposable guest. Run each once with
`sudo ./profile-<revision>` for warmup. Run six pairs in sequence, baseline
first on odd trials and candidate first on even trials. Retain each CSV
with its trial and revision. There is no cache flush between runs.

With the pinned `Build/catalog/gh` artifact present,
`IRNBRU_TEST_LARGE_STORE=1 swift test --filter IrnBruInstallationTests`
reported 185 tests, seven external-fixture skips and zero failures.
This included the >4 GiB dependency, 2,049-package inventory, oversized
journal, partial batches, stale approval and new same-size tampering tests.
The latter alter a sealed dependency after sealing and on reopening a
pending journal, check that publication fails, and exercise recovery after
repair for retained and replaced dependencies.

## Go 1.27.5 final installation

For a fresh `bru install go`, measure from the CLI’s “Installing packages
under /opt/bru” message to successful exit. This excludes approval,
network transfer and preparation. A separate profile of the signed
installer showed frequent `openat` and `fsync` calls. Reusing the parent
directory descriptor for consecutive siblings avoids repeated walks.
SHA-256 formatting now uses direct hex conversion. File syncs and
independent verification passes remain in place.

| Order in Tart | Before (6cf2e8b5) | After (43f895e0) |
| --- | ---: | ---: |
| Before then after | 8.719 s | 4.981 s |
| After then before | 9.705 s | 5.240 s |

Each run used a fresh clone of the same macOS 27.2 guest with a signed
release build. All four installs produced the same 17,326-entry receipt
(SHA-256 `5d7c4b634b0c1477b644aa13d77f948019b289da7afba7c2139e1e81a774705b`).
Each toolchain reported Go 1.27.5 and compiled and ran a small program.

## Onboarding migration baseline, 50 formulae

One fresh macOS 27.2 Tart guest, signed IrnBru 1.0.0-rc.15 build,
Homebrew 7.0.23. Install these roots with Homebrew on an empty prefix.
They resolved to 50 formulae on Dec 28, 2026.

```sh
brew install tree sl figlet fd fzf hyperfine tokei zoxide just dust duf bottom btop \
  xh yq shfmt sd hexyl starship gum p7zip mcfly fnm ninja scc hello lazygit watchexec \
  gitleaks gdu glow imagemagick
```

Use Sensible defaults, choose all 48 selectable packages (m4 and libde265
were indirect), enable removal and Trash, then click Migrate. Measure until
Migration Results, excluding the initial wizard, helper setup and selection.
Sample the guest's accessibility progress messages, process list, Cellar
and /opt/bru/opt about every 0.1–0.2 seconds.

| Interval | Seconds |
| --- | ---: |
| Migrate to approval window | 4.4 |
| Approval window open | 11.9 |
| Approval to “Installing packages” including downloads and preparation | 14.1 |
| Final installation to cleanup message | 3.3 |
| Cleanup message to Migration Results | 24.2 |

Elapsed time was 57.9 seconds, or 46.0 seconds excluding approval.
Cleanup occupied 53% of that working time. The UI showed one unchanged
uninstall message while Homebrew ran 50 separate uninstall processes.
The median interval between process starts was 0.44 seconds. The empty
Cellar and prefix removal were observed about 0.1 seconds apart.

All 50 IrnBru receipts matched the original names and versions. The
trashed Cellar was empty. Hello, fd and ImageMagick ran successfully.
This sample covers core formulae only. It excludes Isotopes and casks.

## Batched Homebrew cleanup

Using the same onboarding options and timing boundaries, test the signed
release build of `3087f3e0` in separate clones. The 50-package inventory
matched the baseline by name and version. For 100 and 200, add the
standalone tools listed below. Times in seconds exclude the interval
while the installation approval window was open.

| Formulae | To approval | Preparation | Final install | Cleanup | Total | brew rm calls |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 50 (baseline) | 4.4 | 14.1 | 3.3 | 24.2 | 46.0 | 50 |
| 50 | 4.5 | 11.4 | 2.8 | 3.0 | 21.8 | 5 |
| 100 | 5.1 | 42.7 | 4.8 | 4.8 | 57.4 | 6 |
| 200 | 6.3 | 81.6 | 13.8 | 8.3 | 110.0 | 8 |

Cleanup starts at the first observed cleanup message and ends at
Migration Results. Each batch contains at most 32 formulae with no
remaining dependents. The 50-formula run removed groups of 32, 4, 6, 3
and 5. Each run showed progress between batches. All names and versions
matched the original inventory, the trashed Cellar was empty, and
`hello`, `fd` and a small ImageMagick render worked. These are single
runs. Preparation includes live downloads and varies with network speed.

<details>
<summary>Additional Homebrew formulae for the larger trials</summary>

Add these to the original 50 for the 100-formula guest.

```text
asciinema b3sum biome cargo-binstall chroma cksfv cloc cmatrix corkscrew
croc curlie dasel doggo dotenv-linter entr fzy ghq gitbatch gomplate gotop
gron hey jless jnv kustomize lazydocker lf loc micro mkcert oh-my-posh peco
pet procs pstree pwgen ruff sops stylua terraform-docs vivid yj abduco
abnfgen abpoa abtop addlicense agedu aha ansifilter
```

Add these to the 100 for the 200-formula guest.

```text
ascii asmfmt astyle avra bwm-ng byacc cabextract catimg ccd2iso cconv chars
asar atasm bas55 bbe bcal bgrep cbfmt cidr clac clzip cmark cocot cppi cppp
cpuid crabz ctop dcp ddh dhex di diffr dipc dpic dssim dtach duff dysk empty
ent eva fblog fend flake flock fst gat gaze gibo goawk gojq lndir lr lstr
lzfse lzip lzsa mawk mbw mdcat mdp mdq mksh mpck nom noti nyan oksh ondir
otree ouch pcal pcalc pgdbf pixd prips pup qbe ragel redir redu retry rgxg
riff sad scdoc shc sic since sleek slurm smenu smu somo spoa srgn stu tere
tgrep
```

</details>

## Cold install comparison, 200 formulae

On a disposable Golden Gate Tart guest, run Homebrew 7.0.23 first, then
IrnBru 1.0.0-rc.16 in its separate empty prefix. Request the same 198
roots from the 200-formula migration above. Both installers pulled in
`m4` and `libde265` as dependencies. Start with empty bottle caches,
update Homebrew before timing, and disable automatic updates and cleanup
for the Homebrew run. Time each install command through exit, including
IrnBru’s automated approval (0.32 s). Exclude inventory checks and removal.

| Command | Wall time | Guest network receive, 1–99% |
| --- | ---: | ---: |
| `brew install` | 149.4 s | 45.4 s |
| `bru install` | 86.0 s | 68.1 s |

All 200 versions and SHA-256 bottle digests matched (481 MB compressed).
Both prefixes passed `hello`, `fd --version` and a 2×2 ImageMagick render.
IrnBru spent 68.9 s downloading and preparing and 10.9 s on final install.
Homebrew first reported pouring at 88.9 s. The network interval measures
guest interface traffic, overlaps other work and includes metadata.
This single pair measures end-to-end time under live network conditions.

## Pangolin onboarding defaults

In a fresh clone of `pangolin-ready`, use the same signed RC16 build and
Sensible defaults. Keep only the preselected 12 packages and leave Homebrew
in place. Sample the visible progress about every quarter second from
approval to Migration Results. This excludes initial resolution, user
interaction, sign-out and cleanup. All 38 packages appeared in `bru list`,
including 26 dependencies. Homebrew retained all 120 formulae.

| Observed stage | Seconds |
| --- | ---: |
| Download and prepare 35 formulae | 59.8 |
| Verify and install formulae through first managed download | 30.3 |
| AWS CLI | 10.3 |
| Google Cloud CLI | 10.5 |
| GitHub CLI through results | 4.4 |
| Total | 115.4 |

The helper awaits the formula batch, then awaits each managed installation
in turn. These last three intervals include download, verification and
publication. They total 25.3 s, an upper bound on savings from overlapping
them with the formula batch in this run. The 35 formula receipts alone
contained 51,892 entries versus 6,054 across the 200-formula set. Go alone
accounted for 17,326. Entry counts describe workload size. The progress
samples cannot attribute individual filesystem costs.

### Repeating the Pangolin benchmark

Use this workload for onboarding performance changes alongside the
200-formula throughput test. Start each run from a new `pangolin-ready`
clone with a signed release-mode app. Keep the original image unchanged.

1. Choose Sensible, enable the helper and leave the package selection at
   its defaults. Disable uninstall and Trash, and skip sign-out.
2. Check the review shows 12 requested, 26 dependencies and 357.1 MB
   of primary downloads. The requested tools are `awscli`, `gcloud-cli`,
   `gh`, `git-lfs`, `go`, `jq`, `node`, `pnpm`, `python@3.13`,
   `python@3.14`, `python@3.15` and `uv`. Record any drift.
3. Time approval to Migration Results. Split at “Installing packages under
   /opt/bru” and the first managed tool status after that. Record when
   verified downloads appear in the helper’s cache. All three should
   ordinarily finish during formula preparation on this workload.
4. Compare all 38 names and versions from `bru list`, check Homebrew still
   lists 120 formulae and discard the clone. Keep profiling separate from
   timing when comparing small differences.

| Pangolin run | Through preparation and verification | Formula install | Managed tail | Total |
| --- | ---: | ---: | ---: | ---: |
| RC16 | 61.4 s | 28.7 s | 25.3 s | 115.4 s |
| Overlap downloads, sampled installer | 57.3 s | 33.2 s | 13.7 s | 104.2 s |
| Overlap plus four sibling files at a time | 50.8 s | 18.1 s | 12.2 s | 81.0 s |

Use the first observed post-approval progress message as time zero.
The final run first showed abseil, one progress message later than
the other runs. Sampling may affect the middle run. Its busiest installer
calls were read, fsync and openat. The first to last formula directories
appeared 18.7 s apart during profiling and 9.1 s apart in the final run.
Both new runs completed all three managed downloads before formula install.
All 38 inventory entries matched. Go, Node and Python with OpenSSL ran
in the final clone. Each row is one live run, so the improvement in
preparation time may include network variation.
