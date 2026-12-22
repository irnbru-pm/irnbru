# mise

`bru install mise` downloads the official Apple Silicon build from
[jdx/mise](https://github.com/jdx/mise/releases). Run `bru upgrade mise`
to update to the version pinned by your IrnBru release. The
[upstream installation guide](https://mise.jdx.dev/installing-mise.html)
recommends the optimized release build on macOS.

IrnBru protects the manager itself. **Tools installed through mise are
user-managed** and can take precedence over Bru commands on PATH.
[Issue #79](https://github.com/irnbru-pm/irnbru/issues/79) tracks approval
for those installs. Follow [mise’s shell setup](https://mise.jdx.dev/getting-started.html)
to activate it. Bru leaves activation up to you, including in Fish.

## Updating the pin

1. Download the arm64 tarball, `SHASUMS256.txt` and its Minisign signature.
   Follow the [upstream verification instructions](https://mise.jdx.dev/installing-mise.html)
   before extracting. For [2026.12.15](https://github.com/jdx/mise/releases/tag/v2026.12.15)
   we verified the signed checksum list and the archive digest.
2. Check the extracted executable with `codesign --verify --strict` and
   inspect `codesign -dv --verbose=3`. The reviewed Developer ID is Jeffrey
   Dickey (`4993Y37DX6`) and the identifier is `dev.jdx.mise`.
3. Update the [worker](../../Native/bru/src/mise.rs) and
   [installer](../../Sources/IrnBruInstallation/Mise.swift) together.
   Pin the archive and each installed file. Keep the binary unchanged,
   include the license and man page, and omit the build dependency file
   and Fish auto-activation hook.
4. Stage with `bru-prepare NEW-DIRECTORY mise`. Verify that the public
   symlink runs the staged binary, `mise doctor` reports
   `self_update_available: no`, and `mise self-update` directs users to
   `bru upgrade mise`. The [instructions file](https://mise.jdx.dev/packaging.html)
   under `lib/mise` disables normal self-updates. The root-owned keg
   protects the executable when `--force` bypasses that check.
