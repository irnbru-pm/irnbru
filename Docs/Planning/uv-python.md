# Signed uv and protected Python installations

Proposal for [vendor packages](https://github.com/irnbru-pm/irnbru/issues/43)
and [Python delegation](https://github.com/irnbru-pm/irnbru/issues/44).

Require both explicit and implicit Python installs to land in a protected
store. A fresh checkout with a missing interpreter must still work on the
first invocation after approval. Keep virtual environments, caches and
installed project packages user-writable. Preserve formula dependencies
on their original resolved kegs.

## Dispatch and automatic downloads

Use the [Cargo dispatch pattern](../../Native/bru/src/integrated/rustup.rs).
Bru owns the public stub and uses `exec` for ordinary commands. The hard
part is that uv can decide it needs Python **after** that handoff. It never
calls the stub again. Do not disable downloads, infer requirements from argv,
or retry a failed command. A retry could run user code twice.

Prefer an upstream hook so the interactive process can retain its vendor
signature. Until one ships, prototype a small IrnBru-signed Isotope for the
interactive client. Keep the untouched vendor release as the preparation
worker's installer. A patched client cannot claim the upstream signature.
Verify the Isotope separately and cover uvx and blessed script invocation.

1. Point managed discovery at `/opt/bru/var/uv/python` in delegated mode.
   Preserve uv's resolution of project pins, script metadata, active
   environments, offline mode and user download policy.
2. In [PythonInstallation::fetch](https://github.com/astral-sh/uv/blob/0.13.13/crates/uv-python-discovery/src/installation.rs#L312),
   branch before `init()` and the store lock. Both ordinary discovery and
   [batched discovery](https://github.com/astral-sh/uv/blob/0.13.13/crates/uv-python-discovery/src/discovery.rs#L1430)
   reach this function with a resolved download. Request that exact key and
   build from Bru. The helper independently verifies the selection against
   pinned metadata. Never trust a client-provided URL, digest or path.
3. After approval and publication, query the installed executable as the
   user and return a managed interpreter in the same invocation. Skip all
   client-side writes to the protected store. On denial, stop before running
   project code. Concurrent requests for the same build should share a job.
4. [Explicit installs](https://github.com/astral-sh/uv/blob/0.13.13/crates/uv-python-commands/src/install.rs#L328)
   initialize and lock the store separately. Route mutations through Bru,
   retaining uv's request parsing, multi-version selection and bin-link
   behavior. Handle upgrade and uninstall too. Keep per-user executable
   links separate from protected minor-version aliases.

Before shipping, compare against upstream on a clean machine for `uv run`,
PEP 723 scripts, `uv sync`, `uv venv`, `uvx`, explicit installs, upgrades
and removals. Test cold and warm runs, concurrent requests, refusal, offline
mode and disabled downloads. Verify user code runs once. Custom install
directories, mirrors, existing user installations and non-CPython builds
need compatibility tests and defined behavior before enabling delegation.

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

A writable managed directory with a symlink to a protected exact-version
directory also failed. With the stock binary, `uv run --managed-python -p
3.13 python -V` attempted to write `EXTERNALLY-MANAGED` through that link.
A missing 3.12 downloaded successfully into the writable directory, leaving
it mutable. This layout fails both the compatibility and protection goals.
