#!/bin/bash
# CodeDirectory identity excludes signing timestamps, but covers code and entitlements.
set -euo pipefail
codesign --verify --strict "$1" 2>/dev/null
identity=$(codesign --display --verbose=4 "$1" 2>&1)
printf '%s\n' "$identity" | awk '/^(CDHash|Authority|TeamIdentifier)=/'
printf '%s\n' "$identity" | grep -q '^CDHash='
