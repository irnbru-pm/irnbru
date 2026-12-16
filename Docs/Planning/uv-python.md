# Signed uv and protected Python installations

See [uv and Python](../Integrations/uv.md) for supported commands and
[the live integration test](../../Tests/Integration/test-uv-install.sh)
for the signed upgrade, interpreter selection and native builds.

Bru dispatches explicit stable CPython requests through the isolated
worker. It runs the same signed uv with a clean home and no configuration.
The worker rewrites the absolute Python build prefix and the install name
of libpython before hashing the tree. The installer seals the approved
files under `/opt/bru/pkg/uv-python@<version>/<version>`. Each exact
patch gets its own receipt, so installing a new patch preserves existing
environments. The public uv and uvx links point to Bru. Their signed
executables under `/opt/bru/opt/uv/bin` are untouched.

## Release maintenance

Update the archive pin in [Rust](../../Native/bru/src/uv.rs) and the
archive and executable pins in [Swift](../../Sources/IrnBruInstallation/UV.swift)
together. Verify the Developer ID requirements for both executables before
pinning. Retain validation for previously published receipts when adding a
release. Test the upgrade from the prior release and ensure the Python
layout, build metadata and dylib install names are still supported.

To exercise the worker and sealer together without changing the live store,
put the reviewed uv binary in a fresh directory as `uv`, export that
directory as `BRU_UV_TEST_ROOT` and run

```sh
cargo test -p bru --lib prepare_uv_pythons -- --ignored
swift test --scratch-path Build/swift-debug --filter uvProtectedPythonLifecycle
```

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
this check for each supported layout. The initial experiment simulated read-only
access. The live test now checks root ownership and helper publication.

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
