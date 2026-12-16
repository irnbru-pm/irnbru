# Signed uv and protected Python installations

Proposal for [vendor packages](https://github.com/irnbru-pm/irnbru/issues/43)
and [Python delegation](https://github.com/irnbru-pm/irnbru/issues/44).

Keep the signed upstream uv and uvx binaries. Use the
[Cargo dispatch pattern](../../Native/bru/src/integrated/rustup.rs) for
explicit protected installs. Let uv resolve interpreters and handle
automatic downloads itself. No Isotope is needed for this scope.

## Two places to find Python

Keep uv's one managed installation directory writable and per-user. Publish
approved interpreters under `/opt/bru/var/uv/python/<uv-installation-key>`.
Expose them as **system** interpreters through executable search. A directory
of uv installation keys alone is insufficient.

- Publish versioned links such as `python3.13` in a protected bin directory.
  Keep exact names such as `python3.13.18` for older patch pins. Check
  collisions before exposing commands in `/opt/bru/bin`. Preserve resolved
  formula dependency paths.
- Use normal PATH discovery where possible. For a private bin directory,
  the stub can set [UV_PYTHON_SEARCH_PATH](https://docs.astral.sh/uv/reference/environment/#uv_python_search_path)
  to the inherited PATH plus that directory. This variable replaces the
  search list, so retain the user's entries and respect explicit overrides.
  Leave child PATH, UV_PYTHON_INSTALL_DIR, download policy and interpreter
  preference alone. Apply discovery consistently to uvx and script launches.
- Use `exec` for ordinary commands. Never retry user code. For explicit
  installs, resolve and reuse approved builds where possible. Distinguish
  local and protected copies on upgrade or uninstall. If both match, show
  the target path before changing anything. Preserve custom install
  directories. Test multi-version requests, bin links and project pins.

## Proposed user documentation

When you use Bru's `uv python install`, Bru protects the approved Python
under `/opt/bru`. Commands such as `uv run`, `uv sync` and `uv venv` can
use that Python. If no suitable interpreter is available, uv may download
its own copy to `~/.local/share/uv/python` by default. These copies are
user-writable. Run `uv python dir` to see your personal installation directory.

[uv prefers an existing managed Python](https://docs.astral.sh/uv/concepts/python-versions/#python-preference)
over a matching Bru installation by default. `--managed-python` excludes
Bru's system interpreters from normal discovery and can trigger a separate
download. To check the base Python for a project, run
`uv run python -c 'import sys; print(sys.base_prefix)'`. To select a specific
protected interpreter, pass its absolute executable path to `--python`.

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
   scratch files and absolute minor-version symlinks. Recreate minor links
   against the published trees under helper control. Correct staging paths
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

With a fresh temporary home and a versioned link on UV_PYTHON_SEARCH_PATH,
`uv run --offline -p 3.13` used the read-only 3.13.18 tree. A venv linked
directly to its exact executable. A missing 3.12 downloaded under the
temporary home. Requesting 3.13 with `--managed-python` downloaded another
copy and ordinary discovery then preferred that copy. With only an exact
`python3.13.18` link, exact lookup succeeded but minor lookup failed.

A writable managed directory with a symlink to a protected exact-version
directory also failed. With the stock binary, `uv run --managed-python -p
3.13 python -V` attempted to write `EXTERNALLY-MANAGED` through that link.
A missing 3.12 downloaded successfully into the writable directory, leaving
it mutable. This layout fails both the compatibility and protection goals.
