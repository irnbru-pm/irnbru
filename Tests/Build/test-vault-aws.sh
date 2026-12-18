#!/bin/bash
# Compare direct AWS commands offline. Neither classifier contacts AWS.
set -euo pipefail
cd "$(dirname "$0")/../.."
vault=${1:?Pass the path to the Automic Vault git repository}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
pin=d8e7bb718d419ec88c2e2cd77ffd781afe2d3168:src/menu-helper/Sources
git -C "$vault" show "$pin/MenubarHelper/main.swift" > "$tmp/helper"
git -C "$vault" show "$pin/MenubarHelperCore/AWSReadOnlyCommandPolicy.swift" > "$tmp/reads"
src=Sources/IrnBruAuthorization
cmp "$tmp/reads" "$src/AWSReadOnlyCommandPolicy.swift"
{
    echo 'import Foundation'
    echo '@testable import IrnBruAuthorization'
    cat "$tmp/reads"
    # Direct AWS clients use request.args. Exclude shebang and aws-s3 routes.
    echo 'private struct ApprovalRequest { let args: [String]; let op = "inject" }'
    echo 'private func awsCommandWords(_ request: ApprovalRequest) -> [String] { request.args }'
    sed -n '11337,11344p;11427,11436p;11450,11498p;20250,20264p;20267,20280p' "$tmp/helper"
    echo 'private func classify(_ request: ApprovalRequest) -> SecretGateRequestClassification {'
    sed -n '11042,11043p' "$tmp/helper"
    echo '}'
    sed -n '/private static let disclosureOperations:/,/^    \]/p; /private static let manualWrites:/,/^    \]/p' "$src/AWSInvocation.swift" | sed 's/private static let/private let/'
    echo 'let services = ['
    sed -n 's/^    case "\([^"]*\)":$/    "\1",/p' "$src/AWSWriteCommandPolicy.swift"
    echo ']'
    cat <<'SWIFT'
let chain = try AWSProfileChain.parse("", selectedProfile: "default")
func compare(_ label: String, _ args: [String]) {
    let vault = classify(ApprovalRequest(args: args))
    let bru = AWSInvocation.isMetadata(args) ? "metadata" : String(describing: AWSInvocation.classification(args, chain: chain))
    print(label, vault, bru, args.joined(separator: " "), separator: "\t")
}
for args in allowed + denied { compare("fixture", args) }
var commands = Set<[String]>()
for table in [awsReadOnlyOperations, AWSInvocation.elevatedOperations, disclosureOperations, manualWrites] {
    for (service, operations) in table {
        for op in operations { commands.insert([service, op]) }
    }
}
for service in services {
    for row in awsWriteRules(service: service).split(separator: "\n") {
        commands.insert([service, String(row.prefix { $0 != " " })])
    }
}
for args in commands.sorted(by: { $0.lexicographicallyPrecedes($1) }) { compare("catalog", args) }
SWIFT
} > "$tmp/main.swift"
swift build --scratch-path Build/audit --disable-automatic-resolution --target IrnBruAuthorization >&2
d=Build/audit/debug
xcrun swiftc -swift-version 6 -target arm64-apple-macos27.0 -I "$d" \
    -Xcc -fmodule-map-file="$PWD/Build/audit/out/Intermediates.noindex/GeneratedModuleMaps/CProcessInfo.modulemap" \
    "$tmp/main.swift" "$d"/{IrnBruAuthorization,CProcessInfo,GraphQL,OrderedCollections,InternalCollectionsUtilities}.o \
    -lbsm -o "$tmp/replay"
"$tmp/replay" > "$tmp/results"
cat "$tmp/results"
cut -f1-3 "$tmp/results" | LC_ALL=C sort | uniq -c | awk '{ print $2, $3, $4, $1 }' > "$tmp/counts"
diff -u - "$tmp/counts" >&2 <<'EXPECTED'
catalog mutating mutating 8793
catalog mutating secretDump 19
catalog readOnly readOnly 7570
catalog secretDump secretDump 189
fixture mutating mutating 3
fixture mutating secretDump 3
fixture mutating unknown 5
fixture readOnly metadata 2
fixture readOnly readOnly 10
fixture secretDump secretDump 2
EXPECTED
