#!/bin/bash
# Compare the two generic decision tables independently of either helper.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
git -C "$vault" show d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources/MenubarHelperCore/DashboardSnapshot.swift > "$tmp/Vault.swift"
cp Sources/IrnBruAuthorization/PolicyTypes.swift "$tmp/IrnBru.swift"
for product in Vault IrnBru; do
    sed -n '/^public enum SecretGateProtection:/,/^}/p; /^public enum SecretGateRequestClassification:/,/^}/p' "$tmp/$product.swift" > "$tmp/main.swift"
    cat >> "$tmp/main.swift" <<'SWIFT'
for access in SecretGateProtection.allCases {
    for operation in SecretGateRequestClassification.allCases {
        print(access.rawValue, operation, access.allows(operation))
    }
}
SWIFT
    swift "$tmp/main.swift" | LC_ALL=C sort > "$tmp/$product.txt"
done
diff -u "$tmp/Vault.txt" "$tmp/IrnBru.txt"
[[ $(wc -l < "$tmp/IrnBru.txt") -eq 42 ]]
echo "42 decisions match across both products. $(grep -c ' true$' "$tmp/IrnBru.txt") permit automatic use."
