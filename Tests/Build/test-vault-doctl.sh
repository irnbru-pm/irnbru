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
    ("account get", .readOnly, .readOnly),
    ("compute droplet list", .readOnly, .readOnly),
    ("compute droplet delete 123", .mutating, .mutating),
    ("compute droplet ssh 123", .unknown, .unknown),
    ("auth token", .secretDump, .secretDump),
    ("auth init", .secretDump, .secretDump),
    ("auth t", .secretDump, .secretDump),
    ("kubernetes cluster get demo", .readOnly, .readOnly),
    ("kubernetes cluster create demo", .mutating, .mutating),
    ("kubernetes cluster upgrade demo", .unknown, .mutating),
    ("projects list", .unknown, .readOnly),
    ("databases connection demo", .unknown, .secretDump),
    ("registry docker-config", .unknown, .secretDump),
    ("kubernetes cluster kubeconfig show demo", .unknown, .secretDump),
    ("compute droplet list --format ID,Other", .readOnly, .unknown),
    ("compute droplet create demo --region nyc1 --size small --image ubuntu --tag-name demo", .mutating, .unknown),
    ("compute droplet delete 123 --force", .mutating, .unknown),
    ("compute droplet ls", .unknown, .readOnly),
]
for (command, vault, irnbru) in fixtures {
    let args = command.components(separatedBy: " ")
    let actual = genericSecretGateRequestClassification(gateID: "doctl", arguments: doctlRequiredArguments + args)
    precondition(actual == vault, "Vault changed for " + command)
    precondition(CloudCommandPolicy.digitalOcean.classify(args) == irnbru, "IrnBru changed for " + command)
}
print("Verified \(fixtures.count) doctl classification pairs")
SWIFT
} > "$tmp/main.swift"
swift -swift-version 6 "$tmp/main.swift"
