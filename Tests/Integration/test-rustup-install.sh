#!/bin/bash
# Live signed services. Approve the manager and toolchain in the normal IrnBru windows.
set -euo pipefail
version=${1:-1.100.1}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo 'Expected a pinned x.y.z release' >&2; exit 2; }
prefix=/opt/bru
"$prefix/bin/bru" install rustup
[[ $(readlink "$prefix/bin/rustup") == bru ]]
project=$(mktemp -d)
trap 'rm -rf "$project"' EXIT
cd "$project"
export HOME="$project/home"
mkdir -p "$HOME"
unset RUSTUP_TOOLCHAIN
expected_status=0
RUSTUP_HOME="$HOME/.local/share/irnbru/rustup" \
    "$prefix/opt/rustup/libexec/bin/rustup" >rustup-upstream.out 2>rustup-upstream.err || expected_status=$?
actual_status=0
"$prefix/bin/rustup" >rustup.out 2>rustup.err || actual_status=$?
diff -u rustup-upstream.err rustup.err
diff -u rustup-upstream.out rustup.out
[[ $actual_status == "$expected_status" ]]
"$prefix/bin/rustup" toolchain install "$version" --profile minimal
[[ $("$prefix/bin/rustup" default) == "$version-"* ]]
root=$("$prefix/bin/rustc" --print sysroot)
[[ $root == "$prefix/pkg/rustup.$version/"* ]]
[[ $(stat -f '%u:%Lp' "$root/bin/rustc") == 0:555 ]]
[[ -f "$root/.irnbru-receipt.json" ]]
"$prefix/bin/rustup" toolchain install "$version" --profile minimal
[[ $("$prefix/bin/rustc" "+$version" --print sysroot) == "$root" ]]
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
"$prefix/bin/cargo" --version
echo "$version" > rust-toolchain
env -u RUSTUP_TOOLCHAIN CARGO_HOME="$project/cargo" "$prefix/bin/cargo" test --offline
