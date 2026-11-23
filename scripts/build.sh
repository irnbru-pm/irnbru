#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
install_app=false
run=false
force=false
for arg in "$@"; do
    case "$arg" in
        --install) install_app=true ;;
        --run) run=true ;;
        --force) force=true ;;
        *) echo 'Usage: scripts/build.sh [--install [--run]] [--force]' >&2; exit 64 ;;
    esac
done
if $run && ! $install_app; then echo '--run requires --install' >&2; exit 64; fi
# Build away from any bundle backing a running service.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
if ! $force && app=$(python3 scripts/build-cache.py read); then
    echo 'Build inputs unchanged; reusing verified signed app.'
    printf '%s\n' "$app"
else
    fingerprint=$(python3 scripts/build-cache.py fingerprint)
    bash scripts/build-app.sh --stage | tee "$log"
    app=$(tail -n 1 "$log")
    python3 scripts/build-cache.py write "$app" "$fingerprint"
fi
codesign --verify --strict --deep "$app"
if [[ -L build/bin/av && $(readlink build/bin/av) == bru ]]; then unlink build/bin/av; fi
if ! $install_app; then exit 0; fi
destination=/Applications/IrnBru.app
if [[ -L "$destination" ]]; then echo "Refusing symlink: $destination" >&2; exit 1; fi
if [[ -e "$destination" ]]; then
    # Accept the predecessor only as an installation to replace, never as an IPC peer.
    codesign --verify --strict -R '=(identifier "dev.mxcl.irnbru" or identifier "com.automicvault.av5") and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU"' "$destination"
fi
if [[ -d "$destination" ]] &&
   [[ "$(bash scripts/signed-code-identity.sh "$destination")" == "$(bash scripts/signed-code-identity.sh "$app")" ]] &&
   codesign --verify --strict --deep "$destination"; then
    echo 'Installed app is current; leaving running services alone.'
    bash scripts/install-cli.sh
    if $run; then open "$destination"; fi
    exit 0
fi
# The predecessor daemon must not publish into the same prefix concurrently.
legacy_service=com.automicvault.av5.bru-installer
if launchctl print "system/$legacy_service" >/dev/null 2>&1; then
    echo 'Stopping the predecessor installer requires administrator authentication.'
    sudo launchctl bootout "system/$legacy_service"
fi
keep_installer=false
refresh_installer=false
service=dev.mxcl.irnbru.bru-installer
if launchctl print "system/$service" >/dev/null 2>&1; then
    if python3 scripts/installer-unchanged.py "$destination" "$app"; then
        keep_installer=true
        echo 'Installer inputs unchanged; keeping the registered service running.'
    else
        refresh_installer=true
    fi
fi
# Verify the copied bundle before replacing an existing installation.
staging=$(mktemp -d /Applications/.IrnBru.XXXXXX)
trap 'rm -f "$log"; if [[ ! -e "$staging/previous.app" ]]; then rm -rf "$staging"; else echo "Previous app preserved at $staging/previous.app" >&2; fi' EXIT
ditto "$app" "$staging/IrnBru.app"
if $keep_installer; then
    # Preserve the running executable's vnode for macOS live code identity checks.
    rm -rf "$staging/IrnBru.app/Contents/Library/PrivilegedHelperTools"
    cp -al "$destination/Contents/Library/PrivilegedHelperTools" "$staging/IrnBru.app/Contents/Library/PrivilegedHelperTools"
fi
codesign --verify --strict --deep "$staging/IrnBru.app"
if $refresh_installer; then
    echo 'Waiting for package work to finish before updating the privileged helper.'
    sudo /usr/bin/python3 -I scripts/stop-installer-for-update.py
fi
# Stop the user service so opening the installed app cannot reuse an older helper.
legacy_target="gui/$(id -u)/com.automicvault.av5.engine"
if launchctl print "$legacy_target" >/dev/null 2>&1; then launchctl bootout "$legacy_target"; fi
legacy_login="$HOME/Library/LaunchAgents/com.automicvault.av5.engine.plist"
if [[ -e "$legacy_login" ]]; then
    # Preserve the old configuration without letting login restart both helpers.
    mv "$legacy_login" "${legacy_login}.disabled.$(date +%s)"
fi
target="gui/$(id -u)/dev.mxcl.irnbru.engine"
if launchctl print "$target" >/dev/null 2>&1; then launchctl bootout "$target"; fi
pkill -u "$(id -u)" -x '(IrnBruHelper|AV5Helper)' || [[ $? == 1 ]]
pkill -u "$(id -u)" -x '(IrnBru|AV5)' || [[ $? == 1 ]]
for ((i=0; i<30; i++)); do
    if ! pgrep -u "$(id -u)" -x '(IrnBru|AV5)' >/dev/null && ! pgrep -u "$(id -u)" -x '(IrnBruHelper|AV5Helper)' >/dev/null; then break; fi
    sleep 1
done
if pgrep -u "$(id -u)" -x '(IrnBru|AV5)' >/dev/null || pgrep -u "$(id -u)" -x '(IrnBruHelper|AV5Helper)' >/dev/null; then
    echo 'IrnBru has not quit; quit it and rerun.' >&2; exit 1
fi
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
if ! mv "$staging/IrnBru.app" "$destination"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
    exit 1
fi
if $refresh_installer; then
    "$destination/Contents/MacOS/IrnBru" --refresh-installed-helper
    "$destination/Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper" --check-installer
    echo 'Updated and verified the privileged helper.'
fi
rm -rf "$staging/previous.app"
mkdir -p build/bin
ln -sfn "$destination/Contents/MacOS/bru" build/bin/bru
bash scripts/install-cli.sh
if $run; then open -n "$destination"; fi
printf '%s\n' "$destination"
if ! $keep_installer && ! $refresh_installer; then
    echo 'Enable the Privileged Helper in IrnBru before installing packages into /opt/bru.'
fi
