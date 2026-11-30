#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
[[ $(id -u) != 0 ]] || { echo 'Run without sudo.' >&2; exit 1; }
[[ $# == 0 ]] || { echo 'Usage: Tests/Integration/test-full-bottle-preparation.sh' >&2; exit 64; }
stage=$(mktemp -d "${TMPDIR:-/tmp}/irnbru-preparation.XXXXXX")
trap 'rm -rf "$stage"' EXIT
MACOSX_DEPLOYMENT_TARGET=27.0 cargo run --locked --manifest-path Cargo.toml -p bru --features integrated --bin bru-prepare -- "$stage/output" zstd
IRNBRU_PREPARED_TEST_ROOT="$stage/output" swift test --scratch-path Build/swift-debug --filter IrnBruInstallationTests
