#!/bin/bash
set -euo pipefail

app=$1
output=$2
resources="$(dirname "$0")/../../Resources"
image=$(mktemp -d)
trap 'rm -rf "$image"' EXIT

ditto "$app" "$image/IrnBru.app"
codesign --verify --deep --strict "$image/IrnBru.app"
ln -s /Applications "$image/Applications"
# Finder's saved layout references this volume name and background filename.
cp "$resources/DMG.jpg" "$image/.background.jpg"
cp "$resources/DMG.DS_Store" "$image/.DS_Store"
hdiutil create -srcfolder "$image" -volname IrnBru -format UDZO "$output"
