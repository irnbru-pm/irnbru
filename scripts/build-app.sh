#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -x AV5 >/dev/null || pgrep -x AV5Helper >/dev/null; then
    echo 'Quit the AV5 app and helper before replacing their signed bundle.' >&2
    exit 1
fi
identity=${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}
swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)
app="$PWD/build/Automic Vault 5.app"
helper="$app/Contents/Library/LoginItems/Automic Vault 5 Helper.app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS"
cp "$bin/AV5" "$app/Contents/MacOS/AV5"
cp "$bin/AV5Helper" "$helper/Contents/MacOS/AV5Helper"
python3 - "$app" "$helper" <<'PY'
import plistlib, sys
for root, identifier, executable, title, agent in [
    (sys.argv[1], 'com.automicvault.av5', 'AV5', 'Automic Vault 5', False),
    (sys.argv[2], 'com.automicvault.av5.helper', 'AV5Helper', 'Automic Vault 5 Helper', True),
]:
    with open(root + '/Contents/Info.plist', 'wb') as f:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleExecutable=executable,
            CFBundleName=title, CFBundleDisplayName=title, CFBundlePackageType='APPL',
            CFBundleVersion='1', CFBundleShortVersionString='5.0.0',
            LSMinimumSystemVersion='27.0', LSUIElement=agent, NSHighResolutionCapable=True), f)
PY
codesign --force --sign "$identity" --options runtime --timestamp "$helper"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
codesign --verify --strict --deep "$app"
printf '%s\n' "$app"
