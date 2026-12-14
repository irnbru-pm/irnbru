import Foundation
import Testing
@testable import IrnBruApp

@Test func partialCleanupKeepsSharedDependenciesAndRemovesOnlyMigratedFormulae() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func directory(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func receipt(_ path: String, _ dependencies: [String], cask: Bool = false) throws {
        let dir = try directory(path)
        let rows = dependencies.map { ["full_name": $0] }
        let runtime: Any = cask ? ["formula": rows] as Any : rows
        try JSONSerialization.data(withJSONObject: ["runtime_dependencies": runtime])
            .write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    try receipt("Cellar/skipped/1", ["middle"])
    try receipt("Cellar/middle/1", ["shared"])
    try receipt("Cellar/shared/1", [])
    try receipt("Cellar/caskdep/1", [])
    try receipt("Cellar/tree/1", [])
    try receipt("Caskroom/unsupported/.metadata", ["caskdep"], cask: true)
    var removed: [String] = []
    let report = try HomebrewCleanup(prefix: root).removeFormulae(["tree", "middle", "shared", "caskdep"]) {
        removed.append($0)
    }
    #expect(removed == ["tree"])
    #expect(!report.failed)
    let notes = report.notes
    #expect(notes.contains("Kept caskdep for unsupported."))
    #expect(notes.contains("Kept shared for middle."))
    #expect(notes.contains("Kept middle for skipped."))
}

@Test func brewRemovalContinuesAfterFailuresAndPreservesTheirDependencies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let brew = root.appendingPathComponent("bin/brew")
    try fm.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
    let script = #"""
    #!/bin/sh
    set -eu
    cd "$(dirname "$0")/.."
    test "$1" = rm && test "$2" = --formula && test "$#" = 3 || exit 5
    test "$HOMEBREW_NO_AUTOREMOVE" = 1 || exit 6
    echo "$3" >> calls
    case "$3" in
      broken) echo "Error: uninstall failed" >&2; exit 1 ;;
      pinned) echo "Error: formula is pinned" >&2; exit 0 ;;
      tool) mv Cellar/tool removed ;;
    esac
    """#
    try Data(script.utf8).write(to: brew)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
    let packages: Set<String> = ["broken", "dependency", "pinned", "tool"]
    for name in packages {
        let path = root.appendingPathComponent("Cellar/\(name)/1")
        try fm.createDirectory(at: path, withIntermediateDirectories: true)
        let deps = name == "broken" ? [["full_name": "dependency"]] : []
        try JSONSerialization.data(withJSONObject: ["runtime_dependencies": deps])
            .write(to: path.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let cleanup = HomebrewCleanup(prefix: root)
    let report = try cleanup.removeFormulae(packages, remove: cleanup.brewRemove)
    #expect(report.failed)
    #expect(report.notes.contains { $0.contains("formula is pinned") })
    #expect(report.notes.contains { $0.contains("uninstall failed") })
    #expect(report.notes.contains("Uninstalled with Homebrew: tool"))
    #expect(try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8) == "broken\npinned\ntool\n")
}

@Test func brewCleanupOnlyRemovesNewlyUnusedTransitiveDependencies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func receipt(_ name: String, _ deps: [String], requested: Bool = false, tap: String = "homebrew/core") throws {
        let dir = root.appendingPathComponent("Cellar/\(name)/1")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fields: [String: Any] = ["source": ["tap": tap], "installed_on_request": requested,
                                     "runtime_dependencies": deps.map { ["full_name": $0] }]
        try JSONSerialization.data(withJSONObject: fields).write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    try receipt("tool", ["middle", "explicit", "av"], requested: true)
    try receipt("middle", ["leaf", "shared"])
    try receipt("leaf", [])
    try receipt("shared", ["shared-child"])
    try receipt("shared-child", [])
    try receipt("skipped", ["shared"], requested: true)
    try receipt("explicit", [], requested: true)
    try receipt("av", [], tap: "automic-vault/isotopes")
    try receipt("unrelated", [])
    let discovery = OnboardingDiscovery.scan(prefixes: [root.path], paths: [])
    var removed: [String] = []
    let report = try HomebrewCleanup(prefix: root).removeFormulae(["tool"], indirect: discovery.indirectDependencies) {
        removed.append($0)
    }
    #expect(removed == ["tool", "middle", "leaf"])
    #expect(!report.failed)
}
