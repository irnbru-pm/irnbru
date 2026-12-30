#!/bin/bash
set -euo pipefail
umask 022
cd "$(dirname "$0")/.."
stage=false
rust_profile=local
for arg in "$@"; do
    case "$arg" in
        --stage) stage=true ;;
        --release) rust_profile=release ;;
        *) echo 'Usage: build-app.sh [--stage] [--release]' >&2; exit 1 ;;
    esac
done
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
python3 Scripts/internal/isotope-catalog.py --check
component_catalog="$PWD/Scripts/internal/component-versions.json"
if [[ $rust_profile == release ]]; then
    export IRNBRU_STRIP_RELEASE_BINARIES=1 IRNBRU_BRU_COMPONENT_VERSION
    IRNBRU_BRU_COMPONENT_VERSION=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bru"])' "$component_catalog")
else
    unset IRNBRU_STRIP_RELEASE_BINARIES
fi
bash Scripts/internal/prepare-aws-launcher.sh
cargo build --profile "$rust_profile" --locked --target-dir Build/Cargo \
    -p bru -p bru-cli -p irnbru-ssh-key -p irnbru-gpg-key \
    --bin bru --bin bru-prepare --bin irnbru-ssh-key --bin irnbru-gpg-key
rust_bin="Build/Cargo/$rust_profile"
swift build --scratch-path Build/swift-release -c release --arch arm64
bin=$(swift build --scratch-path Build/swift-release -c release --arch arm64 --show-bin-path)
output="$PWD/Build"
if $stage; then output=$(mktemp -d "$PWD/Build/staged.XXXXXX"); fi
app="$output/IrnBru.app"
helper="$app/Contents/Library/LoginItems/IrnBru Helper.app"
mkdir -p "$app/Contents/MacOS" "$helper/Contents/MacOS" "$app/Contents/Library/LaunchDaemons" "$app/Contents/Library/PrivilegedHelperTools" "$app/Contents/Resources/Isotopes"
mkdir -p "$helper/Contents/Resources"
# Terminal opens only these fixed commands from the signed bundle.
for tool in az cf doctl hog; do
    command_file="$app/Contents/Resources/Login-$tool.command"
    case "$tool" in
        az) args="login --allow-no-subscriptions" ;;
        hog) args="auth login --read-only" ;;
        *) args="auth login" ;;
    esac
    printf '#!/bin/sh\nexec /opt/bru/bin/%s %s\n' "$tool" "$args" > "$command_file"
    chmod 755 "$command_file"
done
python3 Scripts/internal/prepare-formula-ruby.py "$app/Contents/Helpers/FormulaRuby.app" "$identity"
swift Scripts/prepare-app-icon.swift
swift Scripts/prepare-menu-icon.swift
# AppKit reads the accent from each executable's main bundle.
xcrun actool Resources/Colors.xcassets --platform macosx --minimum-deployment-target 27.0 \
    --compile "$app/Contents/Resources" --output-format human-readable-text
cp "$app/Contents/Resources/Assets.car" "$helper/Contents/Resources/"
rm -rf "$app/Contents/Resources/"{HashiCorpTap,OpenAIToolsTap,MongoDBTap,AWSTap,PopularTaps}
for bundle in "$app" "$helper"; do
    cp Docs/Integrations/intermediaries.md "$bundle/Contents/Resources/Intermediaries.txt"
done
cp Native/bru/src/tap/LICENSE-Homebrew "$app/Contents/Resources/"
cp LICENSE Build/Icons/AppIcon.icns "$component_catalog" "$app/Contents/Resources/"
ln -f "$app/Contents/Resources/AppIcon.icns" "$helper/Contents/Resources/AppIcon.icns"
ditto "$bin/IrnBru_IrnBruApp.bundle" "$app/Contents/Resources/IrnBru_IrnBruApp.bundle"
ditto "$bin/AppUpdater_AppUpdater.bundle" "$app/Contents/Resources/AppUpdater_AppUpdater.bundle"
cp Resources/ApprovalChime.m4a Resources/BackgroundApprovalChime.wav Build/Icons/NSMenuItem.png Build/Icons/NSMenuItem@2x.png "$helper/Contents/Resources/"
cp "$bin/IrnBru" "$app/Contents/MacOS/IrnBru"
cp "$rust_bin/bru" "$app/Contents/MacOS/bru"
cp "$bin/IrnBruHelper" "$helper/Contents/MacOS/IrnBruHelper"
cp "$rust_bin/irnbru-gpg-key" "$helper/Contents/MacOS/IrnBruGPGKey"
rm -f "$helper/Contents/MacOS/IrnBruCLI" "$helper/Contents/MacOS/av" "$helper/Contents/MacOS/av-gpg" "$helper/Contents/MacOS/bru-gpg"
cp "$bin/IrnBruGPG" "$app/Contents/MacOS/bru-gpg"
cp "$rust_bin/irnbru-ssh-key" "$helper/Contents/MacOS/IrnBruSSHKey"
cp "$bin/IrnBruInstaller" "$app/Contents/Library/PrivilegedHelperTools/IrnBruInstaller"
cp "$rust_bin/bru-prepare" "$app/Contents/Library/PrivilegedHelperTools/bru-prepare"
# Strip staged executables before signing. Cargo's build inputs stay intact.
if [[ $rust_profile == release ]]; then
    xcrun strip -S -x "$app/Contents/MacOS/"{IrnBru,bru,bru-gpg} \
        "$helper/Contents/MacOS/"{IrnBruHelper,IrnBruSSHKey,IrnBruGPGKey} \
        "$app/Contents/Library/PrivilegedHelperTools/"{IrnBruInstaller,bru-prepare}
fi
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.bru "$app/Contents/MacOS/bru"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.gpg-key "$helper/Contents/MacOS/IrnBruGPGKey"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.gpg "$app/Contents/MacOS/bru-gpg"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.ssh-key "$helper/Contents/MacOS/IrnBruSSHKey"
codesign --force --sign "$identity" --options runtime --timestamp --identifier dev.mxcl.irnbru.preparer "$app/Contents/Library/PrivilegedHelperTools/bru-prepare"
rm -rf "$app/Contents/Resources/Isotopes"
mkdir -p "$app/Contents/Resources/Isotopes"
cp Isotopes/aws/manifest.json "$app/Contents/Resources/Isotopes/aws-manifest.json"
cp Build/catalog/IrnBruAWS "$app/Contents/Resources/Isotopes/"
python3 - "$app" "$helper" "${IRNBRU_APP_VERSION:-$(<VERSION)}" "$component_catalog" "$rust_profile" <<'PY'
import json, os, plistlib, sys
with open(sys.argv[4]) as catalog:
    versions = json.load(catalog)
release = sys.argv[5] == 'release'
rehearsal = release and os.environ.get('IRNBRU_UPDATE_REHEARSAL') == 'true'
for root, identifier, executable, title, agent in [
    (sys.argv[1], 'dev.mxcl.irnbru', 'IrnBru', 'IrnBru', False),
    (sys.argv[2], 'dev.mxcl.irnbru.helper', 'IrnBruHelper', 'IrnBru Helper', True),
]:
    with open(root + '/Contents/Info.plist', 'wb') as f:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleExecutable=executable,
            CFBundleName=title, CFBundleDisplayName=title, CFBundlePackageType='APPL', CFBundleIconFile='AppIcon',
            CFBundleVersion=str(versions[executable]) if agent and release else sys.argv[3],
            CFBundleShortVersionString=sys.argv[3],
            LSMinimumSystemVersion='27.0', LSUIElement=agent, NSHighResolutionCapable=True, NSAccentColorName='AccentColor',
            **({} if agent else dict(
                IrnBruDoctor=True, IrnBruReleaseBuild=release, IrnBruUpdateRehearsal=rehearsal,
                CFBundleURLTypes=[{'CFBundleURLName': 'dev.mxcl.irnbru.setup', 'CFBundleURLSchemes': ['irnbru']}]
            ))), f)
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
cp "$profile" "$helper/Contents/embedded.provisionprofile"
codesign --force --sign "$identity" --options runtime --timestamp --entitlements "$entitlements" "$helper"
# Reuse matching local builds despite signing timestamp differences.
if [[ $rust_profile == local ]]; then
    for executable in Library/PrivilegedHelperTools/IrnBruInstaller Library/PrivilegedHelperTools/bru-prepare MacOS/bru \
                      'Library/LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper'; do
        candidate="$app/Contents/$executable"
        installed="/Applications/IrnBru.app/Contents/$executable"
        candidate_identity=$(bash Scripts/internal/signed-code-identity.sh "$candidate")
        installed_identity=$(bash Scripts/internal/signed-code-identity.sh "$installed") || installed_identity=
        if [[ "$candidate_identity" == "$installed_identity" ]]; then cp "$installed" "$candidate"; fi
    done
fi
# launchd retains this value until registration is replaced, even if the app moves.
generation=$(python3 Scripts/internal/installer-unchanged.py "$app")
plist="$app/Contents/Library/LaunchDaemons/dev.mxcl.irnbru.bru-installer.plist"
/usr/bin/plutil -insert EnvironmentVariables -dictionary "$plist"
/usr/bin/plutil -insert EnvironmentVariables.IRNBRU_INSTALLER_GENERATION -string "$generation" "$plist"
codesign --force --sign "$identity" --options runtime --timestamp "$app"
# Cached inputs can retain owner-only modes from an earlier build. Other
# users and the isolated _irnbru_prepare account need access after install.
chmod -R go+rX "$app"
codesign --verify --strict --deep "$app"
printf '%s\n' "$app"
