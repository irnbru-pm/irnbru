#!/bin/bash
# Replay the pinned dispatchers without running either CLI.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
tmp=$(mktemp -d)
trap 'rm -r "$tmp"' EXIT
pin=d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources
{
    echo 'import Foundation'
    sed -n '/^public enum SecretGateRequestClassification:/,/^}/p' Sources/IrnBruAuthorization/PolicyTypes.swift
    git -C "$vault" show "$pin/MenubarHelper/main.swift" | sed -n '/^private func railwayRequestClassification(/,/^}/p'
    cat Sources/IrnBruAuthorization/CloudCommandPolicy.swift
    cat <<'SWIFT'

typealias Level = SecretGateRequestClassification
let fixtures: [(String, Level, Level)] = [
    ("status", .readOnly, .readOnly),
    ("whoami", .readOnly, .readOnly),
    ("logs --json", .readOnly, .readOnly),
    ("service status --project alpha --environment prod", .mutating, .mutating),
    ("service restart", .mutating, .mutating),
    ("volume list", .mutating, .mutating),
    ("variables set NAME=fixture", .mutating, .mutating),
    ("deploy", .mutating, .mutating),
    ("run env", .secretDump, .secretDump),
    ("run --environment prod pwd", .secretDump, .secretDump),
    ("local", .secretDump, .secretDump),
    ("shell", .secretDump, .secretDump),
    ("variables list --json", .secretDump, .secretDump),
    ("future", .unknown, .unknown),
    ("variables edit", .unknown, .secretDump),
    ("variables --kv", .unknown, .secretDump),
    ("deployment list --limit=10", .unknown, .readOnly),
    ("ssh", .mutating, .unknown),
    ("connect", .mutating, .unknown),
    ("logs --follow", .readOnly, .unknown),
]
for (command, vault, irnbru) in fixtures {
    let args = command.components(separatedBy: " ")
    precondition(railwayRequestClassification(args) == vault, "Vault changed for " + command)
    precondition(CloudCommandPolicy.railway.classify(args) == irnbru, "IrnBru changed for " + command)
}
print("Verified \(fixtures.count) Railway classification pairs")
SWIFT
} > "$tmp/main.swift"
swift -swift-version 6 "$tmp/main.swift"
