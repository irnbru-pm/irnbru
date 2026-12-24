#!/bin/sh
set -eu
umask 077
prefix=/opt/bru/opt/@GHC@
set -- "$prefix"/lib/ghc-*/lib/package.conf.d
[ "$#" = 1 ] && [ -d "$1" ] || exit 1
lib=$(cd "$1/.." && pwd -P)
mkdir -p "$HOME/Library/Caches/IrnBru"
db=$(mktemp -d "$HOME/Library/Caches/IrnBru/@GHC@.XXXXXXXX")
for conf in "$lib"/package.conf.d/*.conf; do
    # Moving the database changes the meaning of GHC's package root.
    /usr/bin/sed "s|\${pkgroot}|$lib|g" "$conf" > "$db/${conf##*/}"
done
"$prefix/bin/ghc-pkg" --global-package-db="$db" recache >&2
printf '%s\n' "$db"
