# Read-only package plan

From the IrnBru checkout:

```sh
cargo run --locked --manifest-path Tools/PackagePlan/Cargo.toml -- jq
cargo test --locked --manifest-path Tools/PackagePlan/Cargo.toml
```

Uses the committed irnbru snapshot and this tool's Cargo lockfile. Requires Rust
1.96 and the Apple development toolchain. Run as your ordinary user, without
sudo. Only `jq` is accepted; a newly introduced dependency outside `jq` and
`oniguruma` is refused pending review.

Output identifies the current platform's bottle candidates in dependency order,
including versions, URLs, digests, and dependency names. Metadata is fetched from
the official Homebrew API with irnbru's bounded, HTTPS-only catalog client. No
bottles are downloaded, no installed state is read or changed, and no approval or
credential service is contacted. Cargo writes its normal build cache.

The proposed prefix is diagnostic. This does not prove hook, relocation, runtime,
or immutable-dependency compatibility, and the output cannot authorize an install.
See [the publication boundary](../../Docs/adr/0023-irnbru-publication-boundary.md).

## Build-time preparation

`prepare-jq` is a separate developer binary, not an installed management command.
`scripts/prepare-jq.py` invokes it with a fresh private staging directory, verifies
the resolved plan against `jq-plan.json`, and builds the reviewed runtime. It
refuses root, hooks and candidate drift. The ordinary `irnbru-plan jq` command
remains read-only and may show newer candidates that preparation will refuse
until reviewed. Preparation never installs into a system prefix or contacts AV4.
