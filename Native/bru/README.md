# IrnBru Rust components

This directory supplies the `bru` CLI, Homebrew metadata resolver, and isolated
`bru-prepare` worker for the [IrnBru app](../../README.md). The CLI requests
installation, upgrades and removal through signed XPC. The Swift helper reviews
requests; the privileged Swift installer publishes approved changes.

Supported commands: `install`, `upgrade`, `uninstall`, `list`, and `outdated`.
Commands accept unique prefixes (including `out` for `outdated`); `od` also means `outdated`; `ls` is an alias for `list` and `rm` for `uninstall`. `--brew` supports
the documented subset of Homebrew syntax. Run `bru --help` for usage.

The standalone installer, execution environments, service manager, and their
legacy documentation have been removed. Build and install using the [app build script](../../Scripts/build.sh), not a standalone installer.

See the authoritative [architecture decisions](../../Docs/adr/),
[compatibility](../../Docs/Packages/package-compatibility.md), and
[integration plan](../../Docs/Planning/irnbru-integration-plan.md).

```sh
cargo test -p bru -p zb_core
```

Based on [zerobrew](https://github.com/zerobrewhq/zerobrew), using its Apache-2.0
license option. Original license texts and Homebrew BSD-2-Clause notices remain.
[Provenance](../../Docs/Provenance.md) records the imported revision. [The upstream zerobrew README](https://github.com/zerobrewhq/zerobrew/blob/688483c6be75a5ab7dc038f0310c5edb7df57dfc/README.md)
is historical upstream documentation, not IrnBru's supported command surface.

`bru outdated` checks Homebrew packages and prints aligned columns of names, installed versions, and available versions. It installs nothing. Failed or indeterminate checks exit nonzero; current packages produce no output. Isotope updates remain in the app’s reviewed catalog.

Debug builds additionally provide `bru plan FORMULA...` (`p`) to inspect dependency resolution. Release builds do not expose or accept it.

Bare `bru upgrade` checks and upgrades all outdated installed packages, including dependencies and managed GitHub/AWS packages. Each change uses the helper’s review flow. The batch stops on failed discovery, cancellation or upgrade failure.
