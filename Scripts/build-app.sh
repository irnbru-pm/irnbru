#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=false
if [[ ${1:-} == --stage ]]; then stage=true; shift; fi
if [[ $# != 0 ]]; then echo 'Usage: build-app.sh [--stage]' >&2; exit 1; fi
if ! $stage && { pgrep -x '(IrnBru|AV5)' >/dev/null || pgrep -x '(IrnBruHelper|AV5Helper)' >/dev/null || pgrep -x '(IrnBruInstaller|AV5Installer)' >/dev/null; }; then
    echo 'Quit the IrnBru app and helper before replacing their signed bundle.' >&2
    exit 1
fi
if ! $stage && { launchctl print system/com.automicvault.av5.installer >/dev/null 2>&1 || launchctl print system/com.automicvault.av5.irnbru-installer >/dev/null 2>&1 || launchctl print system/com.automicvault.av5.bru-installer >/dev/null 2>&1 || launchctl print system/dev.mxcl.irnbru.bru-installer >/dev/null 2>&1; }; then
    echo 'Unregister the IrnBru installer before replacing its signed bundle.' >&2
    exit 1
fi
identity=${IRNBRU_SIGNING_IDENTITY:-${AV5_SIGNING_IDENTITY:-'Developer ID Application: Max Howell (ZU76A67LGU)'}}
profile=${IRNBRU_HELPER_PROFILE:-${AV5_HELPER_PROFILE:-"$HOME/Library/MobileDevice/Provisioning Profiles/IrnBru_Helper_Developer_ID.provisionprofile"}}
mkdir -p Build
entitlements="$PWD/Build/helper-entitlements.plist"
python3 Scripts/internal/prepare-helper-signing.py "$profile" "$entitlements" "$identity"
./Scripts/prepare-gh.sh
python3 Isotopes/gcloud/scripts/build.py
python3 Scripts/prepare-cf.py
python3 Isotopes/fly/prepare.py
cloud_tools=(az doctl vercel firebase supabase railway)
for tool in "${cloud_tools[@]}"; do python3 Isotopes/cloud/prepare.py "$tool"; done
python3 Scripts/prepare-aws.py
bash Scripts/internal/prepare-aws-launcher.sh
cargo build --release --locked --manifest-path Native/SSHKey/Cargo.toml
cargo build --release --locked --manifest-path Native/GPGKey/Cargo.toml
MACOSX_DEPLOYMENT_TARGET=27.0 cargo build --release --locked --manifest-path Vendor/irnbru/Cargo.toml -p bru --bin bru --bin bru-prepare --features integrated
swift build --scratch-path Build/swift-release -c release --arch arm64
bin=$(swift build --scratch-path Build/swift-release -c release --arch arm64 --show-bin-path)
output="$PWD/Build"
if $stage; then output=$(mktemp -d "$PWD/Build/staged.XXXXXX"); fi
app="$output/IrnBru.app"
helper="$app/Contents/Library/LoginItems/IrnBru Helper.app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$app/Contents/Library/PrivilegedHelperTools" "$app/Contents/Resources/Isotopes"
mkdir -p "$helper/Contents/Resources"
cp Resources/AppIcon.icns "$app/Contents/Resources/"
ditto "$bin/IrnBru_IrnBruApp.bundle" "$app/Contents/Resources/IrnBru_IrnBruApp.bundle"
cp Resources/ApprovalChime.m4a Resources/NSMenuItem.png "$helper/Contents/Resources/"
cp Resources/NSMenuItem@2x.png "$helper/Contents/Resources/"
cp "$bin/IrnBru" "$app/Contents/MacOS/IrnBru"
cp Vendor/irnbru/target/release/bru "$app/Contents/MacOS/bru"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.bru "$app/Contents/MacOS/bru"
cp "$bin/IrnBruHelper" "$helper/Contents/MacOS/IrnBruHelper"
cp Native/GPGKey/target/release/irnbru-gpg-key "$helper/Contents/MacOS/IrnBruGPGKey"
rm -f "$helper/Contents/MacOS/IrnBruCLI" "$helper/Contents/MacOS/av" "$helper/Contents/MacOS/av-gpg" "$helper/Contents/MacOS/bru-gpg"
cp "$bin/IrnBruGPG" "$app/Contents/MacOS/bru-gpg"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.gpg-key "$helper/Contents/MacOS/IrnBruGPGKey"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.gpg "$app/Contents/MacOS/bru-gpg"
cp Native/SSHKey/target/release/irnbru-ssh-key "$helper/Contents/MacOS/IrnBruSSHKey"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.ssh-key "$helper/Contents/MacOS/IrnBruSSHKey"
cp "$bin/IrnBruInstaller" "$app/Contents/Library/PrivilegedHelperTools/IrnBruInstaller"
cp Vendor/irnbru/target/release/bru-prepare "$app/Contents/Library/PrivilegedHelperTools/bru-prepare"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.preparer "$app/Contents/Library/PrivilegedHelperTools/bru-prepare"
# Remove payloads left by an earlier build; tools are downloaded on demand.
rm -rf "$app/Contents/Resources/Isotopes/gh" "$app/Contents/Resources/Isotopes/aws"
for tool in "${cloud_tools[@]}"; do cp "Isotopes/$tool/build/$tool.tgz" "$app/Contents/Resources/Isotopes/$tool.tgz"; done
cp Isotopes/fly/build/fly.tgz "$app/Contents/Resources/Isotopes/fly.tgz"
cp Build/catalog/cf.tgz "$app/Contents/Resources/Isotopes/cf.tgz"
cp Isotopes/gcloud/build/gcloud.tgz "$app/Contents/Resources/Isotopes/gcloud.tgz"
cp Build/catalog/aws-manifest.json Build/catalog/IrnBruAWS "$app/Contents/Resources/Isotopes/"
python3 - "$app" "$helper" "${IRNBRU_APP_VERSION:-5.0.0}" <<'PY'
import plistlib, sys
for root, identifier, executable, title, agent in [
    (sys.argv[1], 'dev.mxcl.irnbru', 'IrnBru', 'IrnBru', False),
    (sys.argv[2], 'dev.mxcl.irnbru.helper', 'IrnBruHelper', 'IrnBru Helper', True),
]:
    with open(root + '/Contents/Info.plist', 'wb') as f:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleExecutable=executable,
            CFBundleName=title, CFBundleDisplayName=title, CFBundlePackageType='APPL',
            CFBundleVersion='1', CFBundleShortVersionString=sys.argv[3],
            LSMinimumSystemVersion='27.0', LSUIElement=agent, NSHighResolutionCapable=True,
            **({} if agent else {'CFBundleIconFile': 'AppIcon', 'CFBundleURLTypes': [{'CFBundleURLName': 'dev.mxcl.irnbru.setup', 'CFBundleURLSchemes': ['irnbru']}]})), f)
with open(sys.argv[1] + '/Contents/Library/LaunchDaemons/dev.mxcl.irnbru.bru-installer.plist', 'wb') as f:
    plistlib.dump(dict(Label='dev.mxcl.irnbru.bru-installer',
        BundleProgram='Contents/Library/PrivilegedHelperTools/IrnBruInstaller',
        MachServices={'dev.mxcl.irnbru.bru-installer': True, 'dev.mxcl.irnbru.bru-installer.lifecycle': True}, ProcessType='Interactive'), f)
maintenance = 'dev.mxcl.irnbru.bru-installer.maintenance'
with open(sys.argv[1] + '/Contents/Library/LaunchDaemons/' + maintenance + '.plist', 'wb') as f:
    plistlib.dump(dict(Label=maintenance, BundleProgram='Contents/Library/PrivilegedHelperTools/IrnBruInstaller',
        ProgramArguments=['IrnBruInstaller', '--retire-installer'], MachServices={maintenance: True}), f)
PY
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.installer "$app/Contents/Library/PrivilegedHelperTools/IrnBruInstaller"
# Reuse identical signed privileged files so installation can preserve their vnodes.
for executable in Library/PrivilegedHelperTools/IrnBruInstaller Library/PrivilegedHelperTools/bru-prepare MacOS/bru; do
    candidate="$app/Contents/$executable"
    installed="/Applications/IrnBru.app/Contents/$executable"
    candidate_identity=$(bash Scripts/internal/signed-code-identity.sh "$candidate")
    installed_identity=$(bash Scripts/internal/signed-code-identity.sh "$installed") || installed_identity=
    if [[ "$candidate_identity" == "$installed_identity" ]]; then cp "$installed" "$candidate"; fi
done
# launchd retains this value until registration is replaced, even if the app moves.
generation=$(python3 Scripts/internal/installer-unchanged.py "$app")
plist="$app/Contents/Library/LaunchDaemons/dev.mxcl.irnbru.bru-installer.plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$plist"
/usr/bin/plutil -insert EnvironmentVariables.IRNBRU_INSTALLER_GENERATION -string "$generation" "$plist"
cp "$profile" "$helper/Contents/embedded.provisionprofile"
codesign --force --sign "$identity" --options runtime --timestamp --entitlements "$entitlements" "$helper"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
codesign --verify --strict --deep "$app"
printf '%s\n' "$app"
