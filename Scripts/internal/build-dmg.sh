#!/bin/bash
set -euo pipefail

app=$1
output=$2
resources="$(dirname "$0")/../../Resources"
work=$(mktemp -d)
image="$work/root"
mkdir "$image"
trap 'rm -rf "$work"' EXIT

ditto "$app" "$image/IrnBru.app"
codesign --verify --deep --strict "$image/IrnBru.app"
ln -s /Applications "$image/Applications"
# Finder's saved layout references this volume name and background filename.
cp "$resources/DMG.jpg" "$image/.background.jpg"
cp "$resources/DMG.DS_Store" "$image/.DS_Store"
cp "$resources/DMG.icns" "$image/.VolumeIcon.icns"
# Creating from a folder drops the root's Finder custom icon flag.
hdiutil create -srcfolder "$image" -volname IrnBru -format UDRW "$work/volume.dmg"
mount="$work/mount"
hdiutil attach -nobrowse -mountpoint "$mount" "$work/volume.dmg"
trap 'hdiutil detach "$mount" && rm -rf "$work"' EXIT
SetFile -a C "$mount"
hdiutil detach "$mount"
trap 'rm -rf "$work"' EXIT
hdiutil convert "$work/volume.dmg" -format UDZO -o "$output"
