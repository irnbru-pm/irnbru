#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
case ${1:-snapshot} in snapshot|allow|deny|denyTwoMinutes|race) ;; *) echo 'Unsupported probe action' >&2; exit 2;; esac
mkdir -p Build
scratch=$(mktemp -d "$PWD/Build/management-probe.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
swift build --scratch-path Build/swift-debug --product ManagementProbe > "$scratch/build.log" 2>&1 || { cat "$scratch/build.log"; exit 1; }
bin=$(swift build --scratch-path Build/swift-debug --show-bin-path)
cp "$bin/ManagementProbe" "$scratch/Probe"
codesign --force --sign "${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-Developer ID Application: Max Howell (ZU76A67LGU)}}" --options runtime --identifier dev.mxcl.irnbru "$scratch/Probe"
"$scratch/Probe" "${1:-snapshot}"
