# irnbru stage one: read-only package planning

Completed November 10, 2026. No bottle publication or migration is enabled.

## Source and boundary inventory

AV5 baseline: `42b07080f39bbfcec275e7c6f0c96fd7efe504c0`.
irnbru import: `c5292391e31a59c650ad76e0d56ff7880ecaedc2`, clean source checkout,
249 tracked files, no configured remote. The full source archive and licensing
are vendored; a SHA-256 inventory records the snapshot. No modifications were
made to the sibling irnbru checkout or its imported source.

| Existing component | Integration treatment |
| --- | --- |
| irnbru `catalog.rs`, `policy.rs`, `zb_core` formula selection/resolution | Reused for diagnostic candidates; AV5 adds a reviewed package allowlist, closure-completeness checks and actual proposed-prefix pourability check. |
| irnbru `manager.rs`, hook worker, extraction/relocation | Not invoked; individually review for unprivileged preparation in stage two. |
| irnbru `identity.rs`, setuid CLI, `vault.rs`/`vault.c` | Not used by the planner; do not deploy their identity transitions, AV4 protocol or detection/recovery-marker policy in AV5. |
| irnbru `execute.rs`, services, mutable `opt` links | Not imported as product behavior; retained dependency safety remains unproved. |
| AV5 `AV5Installer/main.swift`, `Store.swift`, `AWSStore.swift` | Retain root publication, authenticated helper peer, protected filesystem traversal, retained generations, and disabled removal. No new operation exposed. |
| AV5 `Catalog.swift`, `UpdateState.swift` | Existing artifact/signature verification and receipts remain unchanged. The new candidate JSON is not a replacement receipt. |
| AV5 credential gates and UI | Unchanged; installation planning never requests Secrets or approval. |

[ADR 0023](adr/history/0023-irnbru-publication-boundary.md) selects publication authority,
coexistence, future operation binding, and the logical package record. Shared AV
ADR 0081 and its authoritative document headers now scope this integration
without altering shipped AV4 enforcement.

## Checks performed

- `cargo test --locked --manifest-path Tools/PackagePlan/Cargo.toml`: four tests
  passed. Covers dependency ordering, incomplete/duplicate/unrelated/cyclic graphs,
  unreviewed packages, registry mismatch, nonrelocatable bottles, and rejection of
  mutation/path/extra CLI arguments before networking.
- Copied only the committed-source inputs to an independent temporary directory;
  `cargo test --offline --locked` passed there using the local dependency/build
  cache. No sibling checkout was needed. This verifies source independence, not
  byte-for-byte reproducibility or a cold network bootstrap.
- Live `cargo run --locked --manifest-path Tools/PackagePlan/Cargo.toml -- jq`
  resolved `oniguruma` 6.9.10 and `jq` 1.8.2, selecting `arm64_tahoe` bottles on
  this Mac. JSON includes their registry URLs and SHA-256 digests. Versions and
  digests are fetched candidates, not release pins or approvals.
- `swift test`: all 82 existing tests passed (28 installation, 7 core,
  47 authorization).
- Snapshot contents checked against the source revision; imported files and
  license notices retained. No package installation command was run.

One negative test exposed that upstream `resolve_closure` tolerates missing
formula entries. The integration explicitly checks every dependency is present
before producing a plan; the vendor snapshot remains unchanged.

## Remaining limits

No bottle has been downloaded, extracted, signed, published, or run by this
increment. Hook confinement, transformed-tree verification, authenticated
publication, real ownership checks, runtime dependency paths, and crash recovery
are stage-two or later proofs. The running app is unchanged; it does not yet list
`jq`. Broad bottle support and execution gating are not enabled.
