#!/bin/bash
# Compare the two generic decision tables independently of either helper.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
compare_policy() {
    local product=$1
    sed -n '/^public enum SecretGateProtection:/,/^}/p; /^public enum SecretGateRequestClassification:/,/^}/p' "$tmp/$product.swift" > "$tmp/main.swift"
    cat >> "$tmp/main.swift" <<'SWIFT'
for access in SecretGateProtection.allCases {
    for operation in SecretGateRequestClassification.allCases {
        print(access.rawValue, operation, access.allows(operation))
    }
}
SWIFT
    swift "$tmp/main.swift" | LC_ALL=C sort > "$tmp/$product.txt"
}

cp Sources/IrnBruAuthorization/PolicyTypes.swift "$tmp/IrnBru.swift"
compare_policy IrnBru
[[ $(wc -l < "$tmp/IrnBru.txt") -eq 42 ]]
for rev in d8e7bb718d419ec88c2e2cd77ffd781afe2d3168 1a3dd907c8ee393998f8fe0176fccab8253d52a1; do
    git -C "$vault" show "$rev":src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift > "$tmp/Vault.swift"
    compare_policy Vault
    diff -u "$tmp/Vault.txt" "$tmp/IrnBru.txt"
    echo "Vault $rev and IrnBru match on 42 decisions. $(grep -c ' true$' "$tmp/IrnBru.txt") permit automatic use."
done
