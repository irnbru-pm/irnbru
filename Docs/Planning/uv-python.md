# Signed uv and protected Python installations

Proposal for [vendor packages](https://github.com/irnbru-pm/irnbru/issues/43)
and [Python delegation](https://github.com/irnbru-pm/irnbru/issues/44).

Keep Astral’s release binaries intact. Let uv resolve, download and lay out
Python in a private job. Let the IrnBru helper publish approved interpreters
under `/opt/bru/var/uv/python/<uv-installation-key>`. Only root can change
that tree or any parent. Each exact key stays fixed for its lifetime. Keep
virtual environments, caches and installed project packages user-writable.

## Which executable runs?

If `/opt/bru/bin/uv` must itself resolve to the signed binary, use a direct
symlink. Offer protected installs through `bru i python@3.13` with delegation
enabled. Show uv as the source and bru as the update and removal command.
Expose versioned Python commands on PATH subject to normal conflict checks.
Stock uv can find these as system interpreters, but may prefer a user's
existing managed Python. Leave ordinary `uv python install` per-user in
this mode. Keep formula dependencies on their original resolved kegs.

If typing `uv python install 3.13` must produce a protected install, use a
Bru launcher like [rustup](rustup-toolchains.md). The public command then
resolves to Bru. The actual uv process still runs the untouched vendor binary.
Route explicit install, upgrade and uninstall requests through approval.
Reuse matching installs before starting a job. Explain unsupported mutations
instead of silently changing stores. For normal commands, exec the vendor
binary with the original arguments and these defaults in delegated mode:

```sh
UV_PYTHON_INSTALL_DIR=/opt/bru/var/uv/python
UV_PYTHON_DOWNLOADS=never
```

Apply the same defaults to uvx and direct script launches. Audit the blessed
script path and launcher identity checks before shipping a proxy. Preserve
project discovery and avoid changing unrelated uv installations globally.
A missing interpreter during `uv run`, `sync` or `venv` needs an explicit
install. A wrapper cannot intercept an internal download as a subcommand.
These [environment variables](https://docs.astral.sh/uv/reference/environment/)
control discovery and downloads. They grant no write access and do not
guarantee which interpreter a user runs. Never infer Python identity from uv.

## Publication

1. Pin the [upstream macOS archive](https://github.com/astral-sh/uv/releases/tag/0.13.13)
   by digest and verify each executable against its existing
   [Developer ID requirement](../../Sources/IrnBruAuthorization/ToolLauncher.swift).
   Skip bottle relocation and re-signing. Manage uv upgrades through Bru.
2. Run the pinned uv as the isolated preparation account with a fresh home,
   cache and install directory. Use `uv --no-config python install --no-bin <exact-version>`.
   Start with native stable CPython. Accept structured version requests,
   clear inherited settings and exclude custom mirrors and download metadata.
   Record the upstream build, digest and resolved key. A patch version alone
   does not identify a standalone build.
3. Import only the exact version directory into private helper-controlled
   staging. Reject escaping links and unexpected files. Exclude uv's lock,
   scratch files and absolute minor-version symlinks. Correct staging paths
   in Python build metadata before sealing the tree and computing its review
   digest. Reject unexpected residual references. Never execute Python as root.
4. Show the exact build, destination and link changes for approval. Publish
   by atomic rename into an absent key under a protected parent. Serialize
   changes. Never overwrite a key with another build. Keep older patches
   available to existing virtual environments until explicit removal.
   Check command conflicts and warn about broken environments on removal.

## Local experiment

On Apple Silicon with upstream uv 0.13.13, both binaries passed
`codesign --verify --strict`. The Developer ID was OpenAI OpCo, LLC
(`2DC432GLL2`), with identifiers `sh.astral.uv` and `sh.astral.uvx`.
The local Homebrew uv had no Team ID. The downloaded CPython 3.13 executable
was ad hoc signed.

Using a temporary directory with write permissions removed, separate
`.python-version` files selected 3.12.16 and 3.13.18 with `uv venv --managed-python`.
A second 3.12 environment reused the same base. Leave config discovery on
for users. `UV_NO_CONFIG=1` caused the 3.12 pin to be ignored. Explicit
`uv python install --no-bin` failed creating a temporary file even for
an installed version. Automatic acquisition of a missing version also failed
on the read-only directory. Disabling downloads gave a missing-interpreter
diagnostic instead.

Both relocated interpreters ran, but `sysconfig.get_config_var("INCLUDEPY")`
still pointed into the job. Compiling against that path failed to find
`Python.h`. Replacing the old prefix in `_sysconfigdata__darwin_darwin.py`
allowed a C extension to compile and import in both environments. Repeat
this check for each supported layout. The experiment simulated read-only
access. Multi-user ownership, helper publication, upgrades and rollback
still need integration tests.
