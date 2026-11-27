#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity='Developer ID Application: Max Howell (ZU76A67LGU)'
profile="$HOME/Library/MobileDevice/Provisioning Profiles/IrnBru_Helper_Developer_ID.provisionprofile"
app="$PWD/build/ssh-fixture/Helper.app"
mkdir -p "$app/Contents/MacOS"
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruAuthorization/AuthorizationFailure.swift Sources/IrnBruAuthorization/VaultStore.swift Sources/IrnBruAuthorization/KeychainDefaults.swift Sources/IrnBruAuthorization/SSHAgent.swift Tests/Integration/SSHFixture.swift -o "$app/Contents/MacOS/Probe"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f: plistlib.dump(dict(CFBundleIdentifier='dev.mxcl.irnbru.helper',CFBundleExecutable='Probe',CFBundlePackageType='APPL',CFBundleVersion='1'),f)
PY
cp "$profile" "$app/Contents/embedded.provisionprofile"
codesign --force --sign "$identity" --options runtime --entitlements build/helper-entitlements.plist "$app"
if [[ ${1:-} == seed ]]; then
    python3 - "$app/Contents/MacOS/Probe" <<'PY'
import json,subprocess,sys
exe='Native/SSHKey/target/release/irnbru-ssh-key'
def run(request):
    return subprocess.check_output([exe],input=json.dumps(request).encode())
credential=run({'operation':'generate'}).decode()
public=run({'operation':'public','credential':credential}).decode()
subprocess.run([sys.argv[1],'seed'],input=json.dumps({'credential':credential,'public':public}).encode(),check=True)
PY
elif [[ ${1:-} == cleanup || ${1:-} == require-approval ]]; then
    "$app/Contents/MacOS/Probe" "$1"
else
    echo 'Usage: test-ssh-fixture.sh seed|cleanup' >&2; exit 1
fi
