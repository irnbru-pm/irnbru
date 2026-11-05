#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
identity=${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}
probe="$PWD/build/GitHubProbe"
trap 'rm -f "$probe"' EXIT
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Tests/Integration/GitHubProbe.swift -o "$probe"
"$probe"
codesign --force --sign "$identity" --options runtime --identifier com.automicvault.av5 "$probe"
"$probe"
codesign --force --sign "$identity" --options runtime --identifier com.automicvault.av5.gh "$probe"
"$probe"
