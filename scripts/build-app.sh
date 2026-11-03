#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if pgrep -x AV5 >/dev/null || pgrep -x AV5Helper >/dev/null || pgrep -x AV5Installer >/dev/null; then
    echo 'Quit the AV5 app and helper before replacing their signed bundle.' >&2
    exit 1
fi
if launchctl print system/com.automicvault.av5.installer >/dev/null 2>&1; then
    echo 'Unregister the AV5 installer before replacing its signed bundle.' >&2
    exit 1
fi
identity=${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}
./scripts/prepare-gh.sh
swift build -c release --arch arm64
bin=$(swift build -c release --arch arm64 --show-bin-path)
app="$PWD/build/Automic Vault 5.app"
helper="$app/Contents/Library/LoginItems/Automic Vault 5 Helper.app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$app/Contents/Library/PrivilegedHelperTools" "$app/Contents/Resources/Isotopes"
cp "$bin/AV5" "$app/Contents/MacOS/AV5"
cp "$bin/AV5Helper" "$helper/Contents/MacOS/AV5Helper"
cp "$bin/AV5Installer" "$app/Contents/Library/PrivilegedHelperTools/AV5Installer"
cp build/catalog/gh "$app/Contents/Resources/Isotopes/gh"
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
with open(sys.argv[1] + '/Contents/Library/LaunchDaemons/com.automicvault.av5.installer.plist', 'wb') as f:
    plistlib.dump(dict(Label='com.automicvault.av5.installer',
        BundleProgram='Contents/Library/PrivilegedHelperTools/AV5Installer',
        MachServices={'com.automicvault.av5.installer': True}, ProcessType='Interactive'), f)
PY
codesign --force --sign "$identity" --options runtime --timestamp --identifier com.automicvault.av5.installer "$app/Contents/Library/PrivilegedHelperTools/AV5Installer"
codesign --force --sign "$identity" --options runtime --timestamp "$helper"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
codesign --verify --strict --deep "$app"
printf '%s\n' "$app"
