# Rust package engine provenance

IrnBru imported its original local Rust repository at commit
`c5292391e31a59c650ad76e0d56ff7880ecaedc2` on November 10, 2026. The package
engine and CLI now live in `Native/` and are maintained in this repository.
The import derived from https://github.com/zerobrewhq/zerobrew at
`688483c6be75a5ab7dc038f0310c5edb7df57dfc` (version 0.4.2).

The upstream MIT and Apache-2.0 license texts and Homebrew BSD-2-Clause notices
are retained in [the license directory](../Licenses/): `LICENSE-MIT.md`, `LICENSE-APACHE.md`, and `LICENSE-HOMEBREW`.
Use the Apache-2.0 option for zerobrew-derived code; Homebrew-derived portions
remain subject to their BSD-2-Clause notices. New irnbru code is Apache-2.0.

The [architecture decisions](adr/) record IrnBru’s behavior.
The standalone bru entry point and publisher have been removed; the integrated
client delegates publication to the Swift installer through signed XPC.
Inherited zerobrew commands are upstream library development tools, not supported
IrnBru entry points, and must not be installed setuid.

The progress display and parallel preparation pattern are adapted from
[pkgx](https://github.com/pkgxdev/pkgx) commit
`1a9512aa4675e3388ee1854aba5348926e2e9d95`, specifically
`crates/cli/src/spinner.rs`, `crates/lib/src/install_multi.rs`, and the flock
lifetime pattern in `crates/lib/src/install.rs`. Copyright 2022–23 pkgx inc.;
Apache-2.0, retained in `LICENSE-PKGX` and installed with the license notices.
Adaptations bound concurrency, preserve bru's prefix transaction lock, use real
progress totals, and keep publication out of background workers. See the
[focused source review](Archive/Zerobrew/docs/reviews/pkgx-installation.md).

`Native/bru/src/version.rs` adapts Homebrew's `Version` and `PkgVersion` comparison
semantics from `Library/Homebrew/version.rb` and `pkg_version.rb`, with literal
comparison fixtures from `Library/Homebrew/test/version_spec.rb` (reviewed
2026-11-04). Copyright 2009-present Homebrew contributors; BSD-2-Clause,
retained in `LICENSE-HOMEBREW`.
