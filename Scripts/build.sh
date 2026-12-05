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
        *) echo 'Usage: Scripts/build.sh [--install [--run]] [--force]' >&2; exit 64 ;;
    esac
done
if $run && ! $install_app; then echo '--run requires --install' >&2; exit 64; fi
# Build away from any bundle backing a running service.
log=$(mktemp)
trap 'rm -f "$log"' EXIT
if ! $force && app=$(python3 Scripts/internal/build-cache.py read); then
    echo 'Build inputs unchanged; reusing verified signed app.'
    printf '%s\n' "$app"
else
    fingerprint=$(python3 Scripts/internal/build-cache.py fingerprint)
    bash Scripts/build-app.sh --stage | tee "$log"
    app=$(tail -n 1 "$log")
    python3 Scripts/internal/build-cache.py write "$app" "$fingerprint"
fi
codesign --verify --strict --deep "$app"
if [[ -L Build/bin/av && $(readlink Build/bin/av) == bru ]]; then unlink Build/bin/av; fi
if ! $install_app; then exit 0; fi
destination=/Applications/IrnBru.app
if [[ -L "$destination" ]]; then echo "Refusing symlink: $destination" >&2; exit 1; fi
if [[ -e "$destination" ]]; then
    # Accept the predecessor only as an installation to replace, never as an IPC peer.
    codesign --verify --strict -R '=(identifier "dev.mxcl.irnbru" or identifier "com.automicvault.av5") and anchor apple generic and certificate leaf[subject.OU] = "ZU76A67LGU"' "$destination"
fi
if [[ -d "$destination" ]] &&
   [[ "$(bash Scripts/internal/signed-code-identity.sh "$destination")" == "$(bash Scripts/internal/signed-code-identity.sh "$app")" ]] &&
   codesign --verify --strict --deep "$destination"; then
    echo 'Installed app is current; leaving running services alone.'
    if $run; then open "$destination"; fi
    exit 0
fi
# Verify the copied bundle before replacing an existing installation.
staging=$(mktemp -d /Applications/.IrnBru.XXXXXX)
trap 'rm -f "$log"; if [[ ! -e "$staging/previous.app" ]]; then rm -rf "$staging"; else echo "Previous app preserved at $staging/previous.app" >&2; fi' EXIT
ditto "$app" "$staging/IrnBru.app"
# Keep identical executables' vnodes alive across the bundle swap. The app
# decides whether the registered daemon needs replacing when it launches.
for executable in PrivilegedHelperTools/{IrnBruInstaller,bru-prepare} \
                  'LoginItems/IrnBru Helper.app/Contents/MacOS/IrnBruHelper'; do
    previous="$destination/Contents/Library/$executable"
    candidate="$staging/IrnBru.app/Contents/Library/$executable"
    if [[ -f "$previous" && ! -L "$previous" ]] && cmp -s "$previous" "$candidate" &&
       [[ $(stat -f %Lp "$previous") == "$(stat -f %Lp "$candidate")" ]]; then
        ln "$previous" "$staging/reused-executable"
        mv -f "$staging/reused-executable" "$candidate"
    fi
done
codesign --verify --strict --deep "$staging/IrnBru.app"
# Leave the active menu helper connected to its package jobs. The new app
# restarts a stale menu helper after the installer drains those jobs.
legacy_login="$HOME/Library/LaunchAgents/com.automicvault.av5.engine.plist"
if [[ -e "$legacy_login" ]]; then
    # Preserve the old configuration without letting login restart both helpers.
    mv "$legacy_login" "${legacy_login}.disabled.$(date +%s)"
fi
pkill -u "$(id -u)" -x '(IrnBru|AV5)' || [[ $? == 1 ]]
for ((i=0; i<30; i++)); do
    if ! pgrep -u "$(id -u)" -x '(IrnBru|AV5)' >/dev/null; then break; fi
    sleep 1
done
if pgrep -u "$(id -u)" -x '(IrnBru|AV5)' >/dev/null; then
    echo 'IrnBru has not quit; quit it and rerun.' >&2; exit 1
fi
if [[ -e "$destination" ]]; then mv "$destination" "$staging/previous.app"; fi
if ! mv "$staging/IrnBru.app" "$destination"; then
    if [[ -d "$staging/previous.app" ]]; then mv "$staging/previous.app" "$destination"; fi
    exit 1
fi
rm -rf "$staging/previous.app"
mkdir -p Build/bin
ln -sfn "$destination/Contents/MacOS/bru" Build/bin/bru
if $run; then open -n "$destination"; fi
printf '%s\n' "$destination"
