#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.irnbru-release"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/Fly.app"
mkdir -p "$out" "$app/Contents/"{MacOS,Helpers,Resources}
export MACOSX_DEPLOYMENT_TARGET=27.0
GOFLAGS= GOWORK=off GOARCH=arm64 CGO_ENABLED=1 go build -buildvcs=false -mod=readonly -trimpath -tags production,irnbru -ldflags "-X github.com/superfly/flyctl/internal/buildinfo.buildVersion=0.5.16-irnbru.2 -X github.com/superfly/flyctl/internal/buildinfo.buildDate=2026-11-24T00:00:00Z" -o "$app/Contents/Helpers/fly-worker" .
xcrun clang++ -std=c++17 -arch arm64 -fobjc-arc -framework Foundation -framework Security isotope/launcher.mm -o "$app/Contents/MacOS/fly"
cp LICENSE "$app/Contents/Resources/"
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],"wb") as f:
    plistlib.dump(dict(CFBundleIdentifier="dev.mxcl.irnbru.fly", CFBundleName="Fly",CFBundleExecutable="fly",CFBundlePackageType="APPL", CFBundleVersion="1",CFBundleShortVersionString="0.5.16",LSMinimumSystemVersion="27.0"), f)
PY
identity='Developer ID Application: Max Howell (ZU76A67LGU)'
codesign -f -s "$identity" --timestamp --options runtime -i dev.mxcl.irnbru.fly.worker "$app/Contents/Helpers/fly-worker"
codesign -f -s "$identity" --timestamp --options runtime "$app"
codesign --verify --deep --strict "$app"
COPYFILE_DISABLE=1 tar -czf "$out/fly-darwin-arm64.tar.gz" -C "$stage" Fly.app
