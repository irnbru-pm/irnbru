#!/bin/bash
# Exercise the pinned updater's real parser, release filter and asset selector offline.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for package in Version AppUpdater; do
  revision=$(jq -er --arg name "$package" '.pins[] | select(.identity == ($name | ascii_downcase)) | .state.revision' Package.resolved)
  mkdir "$tmp/$package"
  git -C "Build/swift-debug/checkouts/$package" archive "$revision" | tar -x -C "$tmp/$package"
done
cd "$tmp/AppUpdater"
sed -i '' 's@.package(url: "https://github.com/mxcl/Version", from: "[^"]*")@.package(path: "../Version")@' Package.swift
grep -q 'package(path: "../Version")' Package.swift
cat >> Tests/AppUpdaterTests/AppUpdaterTests.swift <<'SWIFT'

extension AppUpdaterTests {
    @MainActor
    func testIrnBruRC() async throws {
        func check(_ current: String, _ tags: [String], candidates: Bool, expected: String?,
                   file: StaticString = #filePath, line: UInt = #line) async throws {
            let releases = try tags.map {
                try release("v" + $0, prerelease: $0.contains("-"), assetName: "IrnBru-" + $0 + ".dmg")
            }
            let installed = try Version.appVersion(from: current)
            XCTAssertEqual(installed.description, current, file: file, line: line)
            let updater = AppUpdater(owner: "irnbru-pm", repo: "irnbru",
                currentVersion: { installed }, fetchReleases: { releases },
                prepareAsset: { _ in fatalError("Checking for updates should never stage an asset") })
            updater.allowPrereleases = candidates
            let match = try await updater.check()
            XCTAssertEqual(match?.version, expected, file: file, line: line)
            XCTAssertEqual(match?.assetName, expected.map { "IrnBru-" + $0 + ".dmg" }, file: file, line: line)
        }
        let final = "1.0.0"
        let first = "1.0.0-rc.1", second = "1.0.0-rc.2", tenth = "1.0.0-rc.10"
        try await check("0.6.0", [first], candidates: false, expected: nil)
        try await check("0.6.0", [first], candidates: true, expected: first)
        try await check(first, [first, "0.6.0"], candidates: true, expected: nil)
        try await check(first, [second], candidates: false, expected: nil)
        try await check(first, [second], candidates: true, expected: second)
        try await check(second, [tenth], candidates: true, expected: tenth)
        try await check(tenth, [second], candidates: true, expected: nil)
        try await check(first, [second, final], candidates: false, expected: final)
        try await check(first, [second, final], candidates: true, expected: final)
        try await check(final, [tenth], candidates: true, expected: nil)
    }
}
SWIFT
swift test --filter testIrnBruRC
