#!/bin/bash
# Compare command classification only. Neither CLI is executed.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
pin=d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources/MenubarHelperCore
{
    echo 'import Foundation'
    sed -n '/^public enum SecretGateRequestClassification:/,/^}/p' Sources/IrnBruAuthorization/PolicyTypes.swift
    git -C "$vault" show "$pin/DoctlRelease.swift" | grep '^public let doctlRequiredArguments'
    git -C "$vault" show "$pin/SecretGateCommandPolicy.swift"
    echo
    cat Sources/IrnBruAuthorization/CloudCommandPolicy.swift
    cat <<'SWIFT'

typealias Level = SecretGateRequestClassification
let fixtures: [(String, Level, Level)] = [
    ("projects list", .readOnly, .readOnly),
    ("functions list --project-ref demo", .readOnly, .readOnly),
    ("inspect db table-sizes", .readOnly, .readOnly),
    ("link --project-ref demo", .mutating, .mutating),
    ("unlink", .mutating, .mutating),
    ("db push", .mutating, .mutating),
    ("db reset", .mutating, .mutating),
    ("functions deploy hello --project-ref demo", .mutating, .mutating),
    ("secrets set DEMO=value", .mutating, .mutating),
    ("secrets unset DEMO", .mutating, .mutating),
    ("future", .unknown, .unknown),
    ("status", .readOnly, .secretDump),
    ("status -o env", .readOnly, .secretDump),
    ("projects api-keys", .unknown, .secretDump),
    ("projects api-keys --project-ref demo --reveal", .unknown, .secretDump),
    ("orgs list", .unknown, .readOnly),
    ("secrets list", .unknown, .readOnly),
    ("functions delete hello", .unknown, .mutating),
    ("projects delete demo", .unknown, .mutating),
    ("projects list --profile work.yaml", .readOnly, .unknown),
    ("inspect db future", .readOnly, .unknown),
    ("db reset --linked", .mutating, .unknown),
]
for (command, vault, irnbru) in fixtures {
    let args = command.components(separatedBy: " ")
    let actual = genericSecretGateRequestClassification(gateID: "supabase", arguments: args)
    precondition(actual == vault, "Vault changed for " + command)
    precondition(CloudCommandPolicy.supabase.classify(args) == irnbru, "IrnBru changed for " + command)
}
print("Verified \(fixtures.count) Supabase classification pairs")
SWIFT
} > "$tmp/main.swift"
swift -swift-version 6 "$tmp/main.swift"
