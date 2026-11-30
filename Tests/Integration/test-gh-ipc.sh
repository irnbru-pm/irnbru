#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
probe="$PWD/Build/GitHubProbe"
trap 'rm -f "$probe"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Tests/Integration/GitHubProbe.swift -o "$probe"
"$probe"
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru "$probe"
"$probe"
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.gh "$probe"
"$probe"
