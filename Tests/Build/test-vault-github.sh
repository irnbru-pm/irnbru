#!/bin/bash
# Offline replay of Vault's actual gh parser, fixtures and built-in writes.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
api=${2:?Pass the pinned api.github.com.json described in Docs/Planning/vault-rc1.md}
[[ $(shasum -a 256 "$api" | cut -d' ' -f1) == a55b57fcffc39630cf31a4f16f9b61dac3a2377af7e8a4ae57a721b4cd279d6d ]]
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pin=d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources
git -C "$vault" show "$pin/MenubarHelper/main.swift" > "$tmp/helper"
{
    echo 'import Foundation'
    echo 'import IrnBruAuthorization'
    git -C "$vault" show "$pin/MenubarHelperCore/GraphQLRequest.swift"
    sed -n '11415,/^}/p;11507,11697p;11717,11781p' "$tmp/helper"
    sed -n '19795,19971p' "$tmp/helper" | sed -n '/^    let .* = \[$/,/^    \]$/p'
    cat <<'SWIFT'
struct Operation: Decodable { let operationId: String }
struct Description: Decodable { let paths: [String: [String: Operation]] }
let api = try JSONDecoder().decode(Description.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
func compare(_ label: String, _ args: [String]) {
    let av = ghRequestClassification(args)
    let bru = IrnBruAuthorization.ghRequestClassification(args)
    let redacted = IrnBruAuthorization.ghRequestClassification(args, redactsRedirects: true)
    print(label, av, bru, redacted, args.joined(separator: " "), separator: "\t")
}
for args in disclosures + unknown + writes + allowed + localWrites + denied { compare("fixture", args) }
for command in ghWriteCommands.keys.sorted() {
    for sub in ghWriteCommands[command]!.sorted() { compare("builtin", [command, sub]) }
}
for route in api.paths.keys.sorted() {
    let endpoint = route.replacing(/\{[^}]+\}/, with: "123")
    for method in api.paths[route]!.keys.sorted() {
        compare("rest", ["api", "--method", method.uppercased(), endpoint, "--include"])
    }
}
SWIFT
} > "$tmp/main.swift"
swift build --scratch-path Build/audit --disable-automatic-resolution --target IrnBruAuthorization >&2
d=Build/audit/debug
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -I "$d" \
    -Xcc -fmodule-map-file="$PWD/Build/audit/out/Intermediates.noindex/GeneratedModuleMaps/CProcessInfo.modulemap" \
    "$tmp/main.swift" "$d"/{IrnBruAuthorization,CProcessInfo,GraphQL,OrderedCollections,InternalCollectionsUtilities}.o \
    -lbsm -o "$tmp/replay"
"$tmp/replay" "$api" > "$tmp/results"
cat "$tmp/results"
# Fail on changes to the reviewed set, including newly broader access.
cut -f1-4 "$tmp/results" | LC_ALL=C sort | uniq -c | awk '{ print $2, $3, $4, $5, $1 }' > "$tmp/counts"
diff -u - "$tmp/counts" >&2 <<'EXPECTED'
builtin mutating mutating mutating 112
fixture localWrite localWrite localWrite 8
fixture mutating mutating mutating 20
fixture mutating unknown unknown 9
fixture readOnly readOnly readOnly 55
fixture secretDump secretDump secretDump 12
fixture unknown unknown unknown 24
rest mutating mutating mutating 615
rest mutating secretDump secretDump 12
rest readOnly readOnly readOnly 651
rest readOnly secretDump secretDump 16
rest readOnly unknown readOnly 4
rest readOnly unknown unknown 3
EXPECTED
