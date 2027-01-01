#!/bin/bash
# Usage: test-catalog-rollback.sh <fresh-tart-guest> <previous-pins.cms>
# Both snapshots must still be valid. Use a disposable guest with no prior catalog.
set -euo pipefail
[[ $# == 2 && -f $2 ]] || exit 64
guest=$1
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
cp "$2" "$scratch/old.cms"
cd "$(dirname "$0")/../.."
cp Native/bru/preparation/core-post-install/pins.cms "$scratch/new.cms"
app="$scratch/Helper.app"
profile=${IRNBRU_HELPER_PROFILE:-"$HOME/Library/MobileDevice/Provisioning Profiles/IrnBru_Helper_Developer_ID.provisionprofile"}
identity=${IRNBRU_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}
mkdir -p "$app/Contents/MacOS"
python3 Scripts/internal/prepare-helper-signing.py "$profile" "$scratch/entitlements.plist" "$identity"
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -package-name irnbru -parse-as-library \
    Sources/IrnBruCore/{IPC,ReviewedCatalog,ReviewedCatalogCache,CatalogRevision}.swift \
    Tests/Integration/CatalogRevisionProbe.swift -o "$app/Contents/MacOS/Probe"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier='dev.mxcl.irnbru.helper',CFBundleExecutable='Probe',CFBundlePackageType='APPL',CFBundleVersion='1'),f)
PY
cp "$profile" "$app/Contents/embedded.provisionprofile"
codesign --force --sign "$identity" --options runtime --entitlements "$scratch/entitlements.plist" "$app"
codesign --verify --strict "$app"
tar -C "$scratch" -cf "$scratch/probe.tar" Helper.app old.cms new.cms
tart exec -i "$guest" bash -ec '
    d=$(mktemp -d)
    trap "rm -rf \"$d\"" EXIT
    cd "$d"
    tar -xf -
    codesign --verify --strict Helper.app
    for mode in first advance offline expiry replay stale-writer disk-replay disk-damage repeat offline; do
        Helper.app/Contents/MacOS/Probe "$mode" old.cms new.cms
    done
' < "$scratch/probe.tar"
