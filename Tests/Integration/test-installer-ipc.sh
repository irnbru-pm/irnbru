#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
probe="$PWD/Build/InstallerProbe"
entitlements="$PWD/Build/installer-probe-entitlements.plist"
trap 'rm -f "$probe" "$entitlements"' EXIT
compile() {
    xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruCore/InstallationIPC.swift Tests/Integration/InstallerProbe.swift -o "$probe"
}
compile
"$probe" reject
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru "$probe"
"$probe" reject
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
PLIST
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.helper --entitlements "$entitlements" "$probe"
"$probe" reject
# Our private signing key allows this temporary probe to impersonate the helper.
compile
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.helper "$probe"
"$probe" status
"$probe" invalid-install
"$probe" remove
"$probe" status

"$probe" aws-state
"$probe" invalid-aws
"$probe" aws-stale

"$probe" jq-state
"$probe" invalid-jq
