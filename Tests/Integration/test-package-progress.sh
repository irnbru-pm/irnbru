#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
clang -fobjc-arc -framework Foundation Native/bru/tests/support/package_progress.m -o "$stage/probe"
"$stage/probe" 2> "$stage/stderr"
printf 'irnbru: human approval requested, waiting for response…\nirnbru: Downloading node…\n' > "$stage/expected"
cmp "$stage/expected" "$stage/stderr"
echo 'PASS: approval and progress notices arrive during synchronous XPC; no-prompt requests stay quiet.'
