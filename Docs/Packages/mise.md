# Proposal for distributing mise

Use the official Apple Silicon release for `bru install mise` and `bru upgrade mise`.
Fetch it on demand and keep only reviewed pins in IrnBru. The [installation guide](https://mise.jdx.dev/installing-mise.html)
recommends the optimized upstream build on macOS and warns that Homebrew’s
build can be larger and slower. The [packaging guide](https://mise.jdx.dev/packaging.html)
asks package managers to own updates.

## Release checked on 2026-12-22

[2026.12.15](https://github.com/jdx/mise/releases/tag/v2026.12.15) passed
`codesign --verify --strict` on the extracted arm64 executable. Its linked
libraries were all system libraries.

| Item | Observed value |
| --- | --- |
| Developer ID | Jeffrey Dickey (`4993Y37DX6`) |
| Signing identifier | `dev.jdx.mise` |
| `mise-v2026.12.15-macos-arm64.tar.gz` SHA-256 | `faabf95980a7394b976e059c09f95d33cc25ea2f7f896950e3d80103bc8520e4` |
| `mise/bin/mise` SHA-256 | `b49fa1881188ddc1b3e79f4667b8f1584be0749a981c4947d1b677fe20fc1ac9` |

The archive matched the release’s SHASUMS256.txt. Its detached signature
was not checked. Verify release provenance before accepting production pins.

## Proposed installation

Follow the [uv archive pin](../../Native/bru/src/uv.rs) and
[helper manifest validation](../../Sources/IrnBruInstallation/UV.swift).
Select the pinned version independently of Homebrew metadata, show the
upstream source before approval and preserve the signed executable unchanged.
Reject unexpected files in the prepared generation. Include the MIT license
and man page. Omit the build dependency file `bin/mise.d` and leave shell
activation opt-in. The archive’s Fish hook runs `mise activate fish | source`
by default and the archive lacks Homebrew’s static completions.

Write this file at `lib/mise-self-update-instructions.toml` inside the keg
and validate its contents alongside the executable.

```toml
message = "Run bru upgrade mise"
```

In an isolated home with networking and writes to the keg denied, invoking
the release through a symlink made `mise doctor` report
`self_update_available: no`. `mise self-update` refused and printed the
command above. Upstream allows `--force` to bypass that check. Keep the keg
root-owned and test forced replacement as an ordinary user before shipping.

This proposal covers mise itself. Tools installed by mise can still shadow
Bru commands on PATH and run outside IrnBru approval. Treat delegated
runtime installation as a separate decision, including [Node](https://github.com/irnbru-pm/irnbru/issues/46).
