#!/bin/bash
set -euo pipefail
app=${1:?Usage: test-rust-bru.sh /path/to/IrnBru.app}
cli="$app/Contents/MacOS/bru"
"$cli" --version | /usr/bin/grep -F '(IrnBru integration)'
[[ $("$cli" --prefix) == /opt/bru ]]
"$cli" p gh | /usr/bin/grep -F 'Automic Vault Isotope'
# Exercise ordinary resolution outside the initial publication allowlist.
"$cli" plan zstd | /usr/bin/grep -F 'homebrew/core'
if "$cli" i jq ../invalid; then echo 'Unexpected invalid-name publication' >&2; exit 1; fi
if "$cli" uninstall jq; then echo 'Unexpected legacy mutation' >&2; exit 1; fi
"$cli" list
printf '%s\n' 'Rust CLI: override, ordinary resolution, mutation preflight and helper inventory passed.'
