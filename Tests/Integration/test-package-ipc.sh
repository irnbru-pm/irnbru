#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
probe=$(mktemp -d)
trap 'rm -rf "$probe"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruCore/IPC.swift Sources/IrnBruCore/PackageIPC.swift Tests/Integration/PackageProbe.swift -o "$probe/probe"
"$probe/probe" reject
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.untrusted-probe "$probe/probe"
"$probe/probe" reject
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.bru "$probe/probe"
"$probe/probe" status
"$probe/probe" plan
"$probe/probe" private-route
"$probe/probe" stale
"$probe/probe" management
"$probe/probe" escape
printf '%s\n' 'Package IPC: unsigned/wrong role rejected; supported role bounded; stale candidate rejected; management denied.'
