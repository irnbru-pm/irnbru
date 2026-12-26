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
