#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
mkdir -p Build
probe="$PWD/Build/IPCProbe"
trap 'rm -f "$probe" "$PWD/Build/probe-entitlements.plist"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruCore/IPC.swift Tests/Integration/Probe.swift -o "$probe"
# Ad-hoc code must not reach even the read-only model.
"$probe" reject
# Same signer, wrong identifier must also fail.
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.untrusted-probe "$probe"
"$probe" reject
# Even the correct role must be rejected if it permits debugger attachment.
cat > Build/probe-entitlements.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
PLIST
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru --entitlements Build/probe-entitlements.plist "$probe"
"$probe" reject
# Deliberately impersonate our app using its own signing key for the positive test.
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruCore/IPC.swift Tests/Integration/Probe.swift -o "$probe"
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru "$probe"
"$probe"
"$probe" invalid-version
rm "$probe"
