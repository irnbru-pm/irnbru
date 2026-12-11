# Rust package engine provenance

IrnBru’s Rust package engine includes code from
[Zerobrew 0.4.2](https://github.com/zerobrewhq/zerobrew/tree/688483c6be75a5ab7dc038f0310c5edb7df57dfc).

The [root LICENSE](../LICENSE) collects the license texts and notices. IrnBru
uses Zerobrew’s Apache-2.0 option. Homebrew-derived portions retain their
BSD-2-Clause terms.

The [architecture decisions](adr/) record IrnBru’s behavior.
The bru client delegates publication to the Swift installer through signed XPC.
Inherited zerobrew commands are upstream library development tools, not supported
IrnBru entry points, and must not be installed setuid.

The progress display and parallel preparation pattern are adapted from
[pkgx](https://github.com/pkgxdev/pkgx) commit
`1a9512aa4675e3388ee1854aba5348926e2e9d95`, specifically
`crates/cli/src/spinner.rs`, `crates/lib/src/install_multi.rs`, and the flock
lifetime pattern in `crates/lib/src/install.rs`. Copyright 2022–23 pkgx inc.;
Apache-2.0, with its attribution in the root LICENSE.
Adaptations bound concurrency, preserve bru's prefix transaction lock, use real
progress totals, and keep publication out of background workers. See the
[focused source review](https://github.com/irnbru-pm/irnbru/blob/4d45003e3689f4ab806e80608c29b3e00ee017d2/Docs/Archive/Zerobrew/pkgx-installation.md).

`Native/bru/src/version.rs` adapts Homebrew's `Version` and `PkgVersion` comparison
semantics from `Library/Homebrew/version.rb` and `pkg_version.rb`, with literal
comparison fixtures from `Library/Homebrew/test/version_spec.rb` (reviewed
2026-11-04). Copyright 2009-present Homebrew contributors; BSD-2-Clause,
with its notice in the root LICENSE.
