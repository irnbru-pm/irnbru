# Rust toolchains

Install Bru’s rustup manager, then request an official toolchain from your normal
shell. These commands use absolute paths so an existing rustup installation
earlier in PATH cannot handle the request.

```sh
bru i rustup
/opt/bru/bin/rustup toolchain install stable
/opt/bru/bin/cargo --version
```

Bru uses the minimal profile by default. For Clippy, rustfmt and the standard
documentation, pass `--profile default`. IrnBru prepares the native toolchain
in an isolated worker. Review the version, release date, components and targets
before installing it for all users of this Mac. Your first successful install selects that toolchain as your default.
Later installs preserve your selection. Use `rustup default TOOLCHAIN` to change it. An existing rustup installation keeps its own settings.

```sh
rustup toolchain install nightly-2026-11-01
cargo +nightly-2026-11-01 test
rustup component add clippy --toolchain stable
rustup target add wasm32-unknown-unknown --toolchain stable
rustup update stable
rustup target remove wasm32-unknown-unknown --toolchain stable
rustup toolchain uninstall nightly-2026-11-01
```

Use the Bru launchers for these commands. A project toolchain file can select an
installed release. If the release or a required component is missing, install it
explicitly. Component and target changes prepare a replacement for review.
Once approved, Cargo builds and build scripts run as your user.

Use `bru upgrade rustup` to update the manager. The protected installer accepts
official native-host channels, dates and versions. Custom toolchains and
distribution mirrors are outside this workflow.

## Cargo tools

With Bru’s Cargo on PATH, `cargo install` uses `cargo binstall` by default
when Bru’s `cargo-binstall` is installed. If Binstall chooses to compile,
Bru fetches that exact crate version and builds it offline. The approval
shows whether you’re installing a publisher release or a source build.

Turn this off in **General → Cargo** to always build from source.
The setting is disabled while Binstall is missing.

Use `--locked` to build from source for one install. Bru downloads the crate
and its dependencies, builds offline, and asks for approval before installing
the executables under `/opt/bru/bin`.

```sh
cargo install --locked ripgrep
bru list
bru uninstall cargo/ripgrep
```

For prebuilt releases, install `cargo-binstall` separately with Bru.

```sh
bru install cargo-binstall
cargo binstall ripgrep
```

The review shows the download host. Use `cargo binstall --only-signed ripgrep`
to require a publisher signature. Explicit `cargo binstall` requests always
require a prebuilt release for your architecture. To allow a source build,
use `cargo install` instead.

Managed installs accept one crate at a time, optionally with an exact version.
Local paths, custom registries and explicit install destinations use Cargo or
Binstall directly.
