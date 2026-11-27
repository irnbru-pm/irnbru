#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source=Isotopes/gh-cli
# Never build local edits under a published source identity.
if [[ -e "$source/.git" && -n $(git -C "$source" status --porcelain --untracked-files=all) ]]; then
    echo 'gh-cli: source has local changes; commit or preserve them before preparing Isotopes.' >&2
    exit 1
fi
git submodule update --init "$source"
if [[ -n $(git -C "$source" status --porcelain --untracked-files=all) ]]; then
    echo 'gh-cli: expected a clean, pinned source checkout.' >&2
    exit 1
fi
echo 'gh-cli: clean published source prepared'
