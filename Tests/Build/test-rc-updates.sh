#!/bin/bash
# Exercise the pinned updater's real parser, release filter and asset selector offline.
set -euo pipefail
if [[ $# == 2 ]]; then
  export IRNBRU_PREVIOUS_DMG="$(realpath "$1")" IRNBRU_CANDIDATE_DMG="$(realpath "$2")"
elif [[ $# != 0 ]]; then
  echo 'Usage: test-rc-updates.sh [previous.dmg candidate.dmg]' >&2
  exit 64
fi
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
    func testIrnBruRCImages() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let previous = env["IRNBRU_PREVIOUS_DMG"], let candidate = env["IRNBRU_CANDIDATE_DMG"] else {
            throw XCTSkip("Supply two signed disk images for bundle verification")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var mounts = [ArchiveExtractor.Mount]()
        func verifyImages() async throws {
            for file in [previous, candidate] {
                let url = URL(fileURLWithPath: file)
                let mount = try await ArchiveExtractor.mount(url, at: root.appendingPathComponent(String(mounts.count)),
                    expectedAppName: "IrnBru.app", limits: .init(.init()))
                mounts.append(mount)
                let app = try XCTUnwrap(Bundle(url: mount.appURL))
                let helper = try XCTUnwrap(Bundle(url: mount.appURL.appendingPathComponent("Contents/Library/LoginItems/IrnBru Helper.app")))
                for bundle in [app, helper] {
                    let version = try Version.appVersion(from: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
                    XCTAssertEqual(url.lastPathComponent, "IrnBru-\(version).dmg")
                }
            }
            try CodeSignature.requireSameDeveloperID(current: XCTUnwrap(Bundle(url: mounts[0].appURL)),
                candidate: XCTUnwrap(Bundle(url: mounts[1].appURL)))
        }
        do {
            try await verifyImages()
        } catch {
            for mount in mounts { await mount.discard() }
            throw error
        }
        for mount in mounts { await mount.discard() }
        try FileManager.default.removeItem(at: root)
    }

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
