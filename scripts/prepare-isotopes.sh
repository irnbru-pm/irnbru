#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
git submodule update --init Isotopes/gh-cli
patch="$PWD/Isotopes/patches/gh-cli-av5.patch"
if git -C Isotopes/gh-cli apply --reverse --check "$patch" 2>/dev/null; then
    echo 'gh-cli: AV5 patch already applied'
else
    git -C Isotopes/gh-cli apply --check "$patch"
    git -C Isotopes/gh-cli apply "$patch"
    echo 'gh-cli: AV5 patch applied'
fi
