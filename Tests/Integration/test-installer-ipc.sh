#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
# With no arguments, test the installed services and existing gh and AWS packages.
# --tart refreshes bru in a disposable guest with a fresh prefix, Homebrew,
# both daemons loaded and passwordless sudo.
guest=
if (( $# )); then
    [[ $# == 2 && $1 == --tart && -n $2 ]] || exit 64
    guest=$2
fi
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
probe="$work/InstallerProbe"
entitlements="$work/entitlements.plist"
compile() {
    xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruCore/InstallationIPC.swift Tests/Integration/InstallerProbe.swift -o "$probe"
}
run() {
    if [[ -z $guest ]]; then
        "$probe" "$1"
    else
        tart exec -i "$guest" bash -ec '
            d=$(mktemp -d)
            trap "rm -rf \"$d\"" EXIT
            cat > "$d/probe"
            chmod 700 "$d/probe"
            "$d/probe" "$1"
        ' bash "$1" < "$probe"
    fi
}
snapshot() {
    tart exec "$guest" sudo -n bash -ec '
        stat -f "%N %i %p %u %g %z" /opt/homebrew /opt/homebrew/bin/brew
        shasum -a256 /opt/homebrew/bin/brew
        find /opt/bru /etc/paths.d -exec stat -f "%N %i %p %u %g %z" {} +
        find /opt/bru /etc/paths.d -type f -exec shasum -a256 {} +
    ' | LC_ALL=C sort
}
compile
# A first authenticated inventory can initialize the protected store.
if [[ -n $guest ]]; then
    codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.helper "$probe"
    run inventory
    codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru "$probe"
    run refresh
    tart exec "$guest" bash -ec '
        cmp /Applications/IrnBru.app/Contents/MacOS/bru /opt/bru/bin/bru
        test "$(stat -f "%u:%Lp" /opt/bru/bin/bru)" = 0:555
        test "$(cat /etc/paths.d/bru)" = /opt/bru/bin
    '
    snapshot > "$work/before"
    rm "$probe"
    compile
fi
run reject
run reject-lifecycle
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru "$probe"
run generation
run reject
run stale-refresh
run stale-homebrew
run wrong-retirement
if [[ -n $guest ]]; then run wrong-maintenance; fi
cat > "$entitlements" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
PLIST
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.helper --entitlements "$entitlements" "$probe"
run reject
rm "$probe"
compile
codesign --force --sign "$identity" --options runtime --identifier dev.mxcl.irnbru.helper "$probe"
run inventory
run reject-lifecycle
run missing-job
run unoffered-hook
run invalid-install
run invalid-aws
run inventory
if [[ -n $guest ]]; then
    snapshot > "$work/after"
    diff -u "$work/before" "$work/after"
else
    run status
    run aws-state
    run aws-stale
fi
