#!/bin/bash
# Local source installer/updater. Build as the invoking user; elevate setup only.
set -euo pipefail

prefix=/opt/bru
signing_identity='Developer ID Application: Max Howell (ZU76A67LGU)'
signing_requirement='identifier "dev.mxcl.bru" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "ZU76A67LGU"'
repo=$(cd "$(dirname "$0")/.." && pwd)

if [[ ${1-} != --privileged ]]; then
    [[ $(uname -s) == Darwin ]] || { echo 'bru requires macOS' >&2; exit 1; }
    [[ $(/usr/bin/sw_vers -productVersion | /usr/bin/cut -d. -f1) -ge 12 ]] || { echo 'macOS 12 or later is required' >&2; exit 1; }
    [[ $EUID != 0 ]] || { echo 'Run this script as your administrator user, without sudo; it elevates setup itself.' >&2; exit 1; }
    /usr/bin/dsmemberutil checkmembership -U "$(id -un)" -G admin | /usr/bin/grep -q 'is a member' || { echo 'A macOS administrator is required.' >&2; exit 1; }
    if [[ ${1-} == --check ]]; then
        command -v cargo >/dev/null
        /usr/bin/xcrun --find clang >/dev/null
        /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -Fq "$signing_identity" || { echo "Missing signing identity: $signing_identity" >&2; exit 1; }
        echo 'Prerequisites available. Installation prefix: /opt/bru. No changes made.'
        exit 0
    fi
    [[ $# == 0 ]] || { echo 'Usage: ./scripts/install.sh [--check]' >&2; exit 2; }
    cd "$repo"
    cargo build --release --locked -p bru --bins --target-dir "$repo/target"
    stage=$(mktemp -d "${TMPDIR:-/tmp}/bru-install.XXXXXX")
    trap 'rm -rf "$stage"' EXIT
    cp target/release/bru target/release/bru-worker "$stage/"
    /usr/bin/codesign --force --sign "$signing_identity" --identifier dev.mxcl.bru --options runtime "$stage/bru"
    /usr/bin/codesign --verify --strict -R "=$signing_requirement" "$stage/bru"
    cp LICENSE-APACHE.md LICENSE-MIT.md LICENSE-HOMEBREW LICENSE-PKGX "$stage/"
    /usr/bin/sudo /bin/bash "$repo/scripts/install.sh" --privileged "$stage"
    echo 'Installed /opt/bru/bin/bru. Open a new login shell, or run it by its absolute path.'
    echo 'Automic Vault must support the Developer ID-signed bru client; subsequent bru updates need no AV restart.'
    exit 0
fi

[[ $EUID == 0 && $# == 2 ]] || { echo 'Invalid privileged installer invocation' >&2; exit 1; }
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
stage=$2
for binary in bru bru-worker; do
    [[ -f $stage/$binary && ! -L $stage/$binary ]] || { echo "Missing regular artifact: $binary" >&2; exit 1; }
    /usr/bin/file "$stage/$binary" | /usr/bin/grep -q 'Mach-O' || { echo "Not a macOS executable: $binary" >&2; exit 1; }
    while IFS= read -r dependency; do
        case "$dependency" in /usr/lib/*|/System/Library/*) ;; *) echo "Refusing non-system runtime dependency: $dependency" >&2; exit 1 ;; esac
    done < <(/usr/bin/otool -L "$stage/$binary" | /usr/bin/awk 'NR > 1 {print $1}')
done

if ! dscl . -read /Users/irnbru >/dev/null 2>&1; then
    if dscl . -read /Groups/irnbru >/dev/null 2>&1; then
        echo 'An irnbru group exists without its service account; resolve this manually.' >&2; exit 1
    fi
    used=$( { dscl /Search -list /Users UniqueID; dscl /Search -list /Groups PrimaryGroupID; } | awk '{print $NF}')
    account_id=0
    for candidate in $(seq 400 499); do
        if ! printf '%s\n' "$used" | grep -qx "$candidate"; then account_id=$candidate; break; fi
    done
    [[ $account_id != 0 ]] || { echo 'No free service UID/GID between 400 and 499' >&2; exit 1; }
    dscl . -create /Groups/irnbru
    dscl . -create /Groups/irnbru PrimaryGroupID "$account_id"
    dscl . -create /Groups/irnbru Password '*'
    dscl . -create /Users/irnbru
    dscl . -create /Users/irnbru UniqueID "$account_id"
    dscl . -create /Users/irnbru PrimaryGroupID "$account_id"
    dscl . -create /Users/irnbru NFSHomeDirectory /var/empty
    dscl . -create /Users/irnbru UserShell /usr/bin/false
    dscl . -create /Users/irnbru Password '*'
    dscl . -create /Users/irnbru IsHidden 1
fi

uid=$(dscl . -read /Users/irnbru UniqueID | awk '{print $2}')
gid=$(dscl . -read /Groups/irnbru PrimaryGroupID | awk '{print $2}')
[[ $uid =~ ^[0-9]+$ && $gid =~ ^[0-9]+$ && $uid -ge 200 && $gid -ge 200 ]] || { echo 'Unsafe existing irnbru identity' >&2; exit 1; }
[[ $(dscl . -read /Users/irnbru PrimaryGroupID | awk '{print $2}') == "$gid" ]] || { echo 'irnbru primary group mismatch' >&2; exit 1; }
[[ $(dscl . -read /Users/irnbru NFSHomeDirectory | awk '{print $2}') == /var/empty ]] || { echo 'Existing irnbru account is not a service account' >&2; exit 1; }
[[ $(dscl . -read /Users/irnbru UserShell | awk '{print $2}') == /usr/bin/false ]] || { echo 'Existing irnbru account has an interactive shell' >&2; exit 1; }

ensure_directory() {
    local path=$1 owner=$2 group=$3 mode=$4
    [[ ! -L $path ]] || { echo "Refusing symlink directory: $path" >&2; exit 1; }
    if [[ -e $path ]]; then
        [[ -d $path && $(stat -f '%u' "$path") == "$owner" ]] || { echo "Unexpected owner/type: $path" >&2; exit 1; }
    else
        mkdir "$path"
        chown "$owner:$group" "$path"
    fi
    chmod "$mode" "$path"
}

ensure_directory /opt 0 0 755
ensure_directory "$prefix" 0 0 755
ensure_directory "$prefix/libexec" 0 0 755
for dir in pkg bin sbin opt lib include share etc var tmp .state; do
    ensure_directory "$prefix/$dir" "$uid" "$gid" 755
done
for dir in var/cache var/cache/bru; do
    ensure_directory "$prefix/$dir" "$uid" "$gid" 755
done
chmod 700 "$prefix/tmp"

# Coordinate with package operations before replacing the worker/executable.
lock="$prefix/.state/install.lock"
[[ ! -L $lock ]] || { echo 'Invalid package lock' >&2; exit 1; }
touch "$lock"
chown "$uid:$gid" "$lock"
chmod 600 "$lock"
# shlock does not share flock semantics. Use a tiny system-compiled lock holder
# so package operations and installer updates use exactly the same kernel lock.
lock_source=$(mktemp /private/tmp/bru-lock.XXXXXX)
lock_binary="$lock_source.bin"
trap 'rm -f "$lock_source" "$lock_binary"' EXIT
cat > "$lock_source" <<'C'
#include <sys/file.h>
#include <fcntl.h>
#include <unistd.h>
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int fd = open(argv[1], O_RDWR | O_NOFOLLOW);
    if (fd < 0 || flock(fd, LOCK_EX)) return 1;
    execv(argv[2], argv + 2);
    return 1;
}
C
/usr/bin/xcrun clang -x c "$lock_source" -o "$lock_binary"
export signing_requirement
"$lock_binary" "$lock" /bin/bash -eu -s -- "$stage" "$prefix" "$uid" "$gid" <<'SETUP'
stage=$1 prefix=$2 uid=$3 gid=$4
for binary in bru bru-worker; do
    tmp=$(mktemp "$prefix/libexec/.$binary.XXXXXX")
    cp "$stage/$binary" "$tmp"
    chmod 755 "$tmp"
    if [[ $binary == bru ]]; then
        /usr/bin/codesign --verify --strict -R "=$signing_requirement" "$tmp"
    else
        /usr/bin/codesign --force --sign - "$tmp"
    fi
    if [[ $binary == bru ]]; then chown "$uid:$gid" "$tmp"; chmod 6555 "$tmp"; else chown root:wheel "$tmp"; fi
    mv -f "$tmp" "$prefix/libexec/$binary"
done
# Root records the protected package account; AV authenticates the stable signer.
enrollment=$(mktemp "$prefix/libexec/.av-client.XXXXXX")
printf '{"protocolVersion":2,"uid":%s,"gid":%s}\n' "$uid" "$gid" > "$enrollment"
chmod 644 "$enrollment"
mv -f "$enrollment" "$prefix/libexec/av-client.json"
for command in bru brx; do
    if [[ -e $prefix/bin/$command || -L $prefix/bin/$command ]]; then
        [[ -L $prefix/bin/$command && $(readlink "$prefix/bin/$command") == ../libexec/bru ]] || { echo "Refusing to replace existing bin/$command" >&2; exit 1; }
    else
        ln -s ../libexec/bru "$prefix/bin/$command"
    fi
done
mkdir -p "$prefix/libexec/licenses"
cp "$stage"/LICENSE-* "$prefix/libexec/licenses/"
chown -R root:wheel "$prefix/libexec/licenses"
chmod -R a+rX,go-w "$prefix/libexec/licenses"
[[ ! -L /etc/paths.d/bru ]] || { echo 'Refusing symlink /etc/paths.d/bru' >&2; exit 1; }
path_file=$(mktemp /etc/paths.d/.bru.XXXXXX)
printf '%s\n' "$prefix/bin" > "$path_file"
chmod 644 "$path_file"
mv -f "$path_file" /etc/paths.d/bru
SETUP
