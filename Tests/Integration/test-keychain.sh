#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
profile=${IRNBRU_HELPER_PROFILE:-${AV5_HELPER_PROFILE:-"$HOME/Library/MobileDevice/Provisioning Profiles/IrnBru_Helper_Developer_ID.provisionprofile"}}
mkdir -p Build
scratch=$(mktemp -d "$PWD/Build/keychain-test.XXXXXX")
app="$scratch/Helper.app"
account="validation-$(uuidgen)"
mkdir -p "$app/Contents/MacOS"
fixture=Tests/Integration/KeychainProbe.swift
if [[ ${1:-} == --build-locked-store-probe || ${1:-} == --build-revocation-probe ]]; then
    # Build only. This executable belongs in a disposable guest and has
    # no host-side seed or cleanup modes.
    fixture=Tests/Integration/LockedStoreProbe.swift
    trap 'rm -rf "$scratch"' EXIT
else
    trap 'if [[ -x "$app/Contents/MacOS/Probe" ]]; then "$app/Contents/MacOS/Probe" delete "$account" >/dev/null 2>&1 || true; "$app/Contents/MacOS/Probe" delete "$account" dev.mxcl.irnbru.aws-sso >/dev/null 2>&1 || true; "$app/Contents/MacOS/Probe" delete "$account" dev.mxcl.irnbru.gcloud-oauth >/dev/null 2>&1 || true; fi; rm -rf "$scratch"' EXIT
fi
python3 Scripts/internal/prepare-helper-signing.py "$profile" "$scratch/entitlements.plist" "$identity"
if [[ ${1:-} == --build-revocation-probe ]]; then
    swift build --scratch-path Build/revocation-probe --disable-automatic-resolution --build-tests >&2
    d=Build/revocation-probe/debug
    xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library -package-name irnbru \
        -I "$d" -Xcc -fmodule-map-file="$PWD/Build/revocation-probe/out/Intermediates.noindex/GeneratedModuleMaps/CProcessInfo.modulemap" \
        Tests/Integration/RevocationProbe.swift Tests/Integration/RailwayApprovalProbe.swift Tests/Integration/IsotopeUpdateProbe.swift Tests/Integration/SSHPermissionsProbe.swift Tests/Integration/GPGPermissionsProbe.swift Tests/Integration/SessionPermissionsProbe.swift Tests/Integration/GitHubAuthProbe.swift Tests/Integration/SessionAuthProbe.swift "$d"/ExecutableModules/IrnBruHelper*testable.o "$d"/*.o \
        -lbsm -o "$app/Contents/MacOS/Probe"
elif [[ ${1:-} == --build-locked-store-probe ]]; then
    swift build --scratch-path Build/grant-probe --disable-automatic-resolution --target IrnBruAuthorization >&2
    d=Build/grant-probe/debug
    xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library -package-name irnbru \
        -I "$d" -Xcc -fmodule-map-file="$PWD/Build/grant-probe/out/Intermediates.noindex/GeneratedModuleMaps/CProcessInfo.modulemap" \
        "$fixture" "$d"/{IrnBruAuthorization,CProcessInfo,GraphQL,OrderedCollections,InternalCollectionsUtilities}.o \
        -lbsm -o "$app/Contents/MacOS/Probe"
else
    xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -parse-as-library Sources/IrnBruAuthorization/AuthorizationFailure.swift Sources/IrnBruAuthorization/VaultStore.swift Sources/IrnBruAuthorization/KeychainDefaults.swift Sources/IrnBruAuthorization/SecretSummary.swift "$fixture" -o "$app/Contents/MacOS/Probe"
fi
python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib,sys
with open(sys.argv[1],'wb') as f:
    plistlib.dump(dict(CFBundleIdentifier='dev.mxcl.irnbru.helper',CFBundleExecutable='Probe',CFBundlePackageType='APPL',CFBundleVersion='1'),f)
PY
if [[ ${1:-} == --build-revocation-probe && -n ${IRNBRU_SSH_PROCESSOR:-} ]]; then
    cp "$IRNBRU_SSH_PROCESSOR" "$app/Contents/MacOS/IrnBruSSHKey"
fi
if [[ ${1:-} == --build-revocation-probe && -n ${IRNBRU_GPG_PROCESSOR:-} ]]; then
    cp "$IRNBRU_GPG_PROCESSOR" "$app/Contents/MacOS/IrnBruGPGKey"
fi
cp "$profile" "$app/Contents/embedded.provisionprofile"
codesign --force --sign "$identity" --options runtime --entitlements "$scratch/entitlements.plist" "$app"
codesign --verify --strict "$app"
if [[ ${1:-} == --build-locked-store-probe || ${1:-} == --build-revocation-probe ]]; then
    trap - EXIT
    echo "$app"
    exit 0
fi
if [[ ${1:-} == seed-gh || ${1:-} == delete-gh || ${1:-} == seed-aws || ${1:-} == delete-aws ]]; then
    "$app/Contents/MacOS/Probe" "$1" "$account"
    exit
fi
"$app/Contents/MacOS/Probe" attributes "$account"
for service in dev.mxcl.irnbru.signing-validation dev.mxcl.irnbru.aws-sso dev.mxcl.irnbru.gcloud-oauth; do
    "$app/Contents/MacOS/Probe" write "$account" "$service"
    "$app/Contents/MacOS/Probe" read "$account" "$service"
    for role in dev.mxcl.irnbru dev.mxcl.irnbru.installer dev.mxcl.irnbru.gh dev.mxcl.irnbru.gcloud dev.mxcl.irnbru.aws-launcher dev.mxcl.irnbru.ssh-key dev.mxcl.irnbru.gpg dev.mxcl.irnbru.gpg-key; do
        cp "$app/Contents/MacOS/Probe" "$scratch/UnentitledProbe"
        codesign --force --sign "$identity" --options runtime --identifier "$role" "$scratch/UnentitledProbe"
        "$scratch/UnentitledProbe" reject "$account" "$service"
    done
    "$app/Contents/MacOS/Probe" delete "$account" "$service"
    "$app/Contents/MacOS/Probe" absent "$account" "$service"
done
