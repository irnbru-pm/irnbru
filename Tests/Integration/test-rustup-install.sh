#!/bin/bash
# Live signed services. Approve the manager and toolchain in the normal IrnBru windows.
set -euo pipefail
version=${1:-1.100.1}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected a pinned x.y.z release' >&2; exit 2; }
prefix=/opt/bru
"$prefix/bin/bru" install rustup
[[ $(readlink "$prefix/bin/rustup") == bru ]]
"$prefix/bin/rustup" toolchain install "$version" --profile minimal
root=$("$prefix/bin/rustc" "+$version" --print sysroot)
[[ $root == "$prefix/pkg/rustup.$version/"* ]]
[[ $(stat -f '%u:%Lp' "$root/bin/rustc") == 0:555 ]]
[[ -f "$root/.irnbru-receipt.json" ]]
"$prefix/bin/rustup" toolchain install "$version" --profile minimal
[[ $("$prefix/bin/rustc" "+$version" --print sysroot) == "$root" ]]
project=$(mktemp -d)
trap 'rm -rf "$project"' EXIT
cd "$project"
mkdir src
cat > Cargo.toml <<'TOML'
[package]
name = "bru_probe"
version = "0.1.0"
edition = "2021"
TOML
cat > src/lib.rs <<'RUST'
/// ```
/// assert_eq!(bru_probe::answer(), 42);
/// ```
pub fn answer() -> u8 { 42 }
RUST
echo "$version" > rust-toolchain
env -u RUSTUP_TOOLCHAIN CARGO_HOME="$project/cargo" "$prefix/bin/cargo" test --offline
