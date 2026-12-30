# mise

`bru install mise` downloads the official Apple Silicon build from
[jdx/mise](https://github.com/jdx/mise/releases). Run `bru upgrade mise`
to update to the version in the signed catalog. The
[upstream installation guide](https://mise.jdx.dev/installing-mise.html)
recommends the optimized release build on macOS.

IrnBru protects the manager itself. **Tools installed through mise are
user-managed** and can take precedence over Bru commands on PATH.
[Issue #79](https://github.com/irnbru-pm/irnbru/issues/79) tracks approval
for those installs. Follow [mise’s shell setup](https://mise.jdx.dev/getting-started.html)
to activate it. Bru leaves activation up to you, including in Fish.

## Updating the catalog

The [vendor updater](package-compatibility.md#vendor-releases) verifies the
Minisign signature on `SHASUMS256.txt`, the archive digest and the Apple
Developer ID for `dev.jdx.mise` (team `4993Y37DX6`). The installer checks
the executable, license, man page and Bru’s self-update instructions.
Staging omits the build dependency file and Fish auto-activation hook.

The [instructions file](https://mise.jdx.dev/packaging.html) under
`lib/mise` directs `mise self-update` to `bru upgrade mise`. The root-owned
keg protects the executable when `--force` bypasses that check.
