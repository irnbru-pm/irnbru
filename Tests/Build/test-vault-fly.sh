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
    echo
    cat Sources/IrnBruAuthorization/AuthorizationFailure.swift
    grep '^public enum CredentialOperation:' Sources/IrnBruAuthorization/RequestLedger.swift
    cat Sources/IrnBruAuthorization/FlyContext.swift
    cat <<'SWIFT'

typealias Level = SecretGateRequestClassification
// Arguments and the worker's resolved Cobra command are separate inputs.
let fixtures: [(String, String, Level, Level)] = [
    ("status -a alpha", "status", .readOnly, .readOnly),
    ("apps list", "apps list", .readOnly, .readOnly),
    ("auth whoami", "auth whoami", .readOnly, .readOnly),
    ("machine status demo", "machine status", .readOnly, .readOnly),
    ("secrets list", "secrets list", .readOnly, .readOnly),
    ("deploy -a alpha", "deploy", .mutating, .mutating),
    ("scale count 2", "scale count", .mutating, .mutating),
    ("secrets set DEMO=value", "secrets set", .mutating, .mutating),
    ("auth logout", "auth logout", .mutating, .mutating),
    ("auth token", "auth token", .secretDump, .secretDump),
    ("logs -a alpha", "logs", .unknown, .unknown),
    ("orgs list", "orgs list", .unknown, .readOnly),
    ("machines ls", "machines list", .unknown, .readOnly),
    ("machine stop demo", "machine stop", .unknown, .mutating),
    ("tokens create deploy -a alpha", "tokens create deploy", .unknown, .secretDump),
    ("deploy --remote-only", "deploy", .mutating, .unknown),
    ("status --debug", "status", .readOnly, .unknown),
    ("deploy", "status", .mutating, .unknown),
]
for (command, path, vault, irnbru) in fixtures {
    let args = command.components(separatedBy: " ")
    let actual = genericSecretGateRequestClassification(gateID: "flyctl", arguments: args)
    precondition(actual == vault, "Vault changed for " + command)
    let context = FlyContext(app: nil, command: "flyctl " + path)
    precondition(context.classify(args) == irnbru, "IrnBru changed for " + command)
}
print("Verified \(fixtures.count) Fly classification pairs")
SWIFT
} > "$tmp/main.swift"
swift -swift-version 6 "$tmp/main.swift"
