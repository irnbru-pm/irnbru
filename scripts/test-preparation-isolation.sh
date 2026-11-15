#!/bin/bash
# Requires install-preparation.sh once; no live installations or credentials touched.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $EUID != 0 ]] || { echo 'Run as your normal user.' >&2; exit 1; }
MACOSX_DEPLOYMENT_TARGET=27.0 cargo build --locked --manifest-path Vendor/irnbru/Cargo.toml -p bru --features integrated --bin bru-isolation-probe
stage=$(mktemp -d /private/tmp/irnbru-isolation.XXXXXX)
trap 'sudo rm -rf "$stage"' EXIT
chmod 755 "$stage"
cp Vendor/irnbru/target/debug/bru-isolation-probe "$stage/probe"
printf 'isolation sentinel' > "$stage/sentinel"
chmod 666 "$stage/sentinel"
sudo mkdir "$stage/job"
sudo chown _irnbru_prepare:_irnbru_prepare "$stage/job"
sudo chmod 700 "$stage/job"
printf '\001' | sudo -u _irnbru_prepare /usr/bin/env -i PATH=/usr/bin:/bin HOME=/var/empty "$stage/probe" "$stage/job" "$stage/sentinel" "${@}"
test "$(cat "$stage/sentinel")" = 'isolation sentinel'
