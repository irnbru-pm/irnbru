import Foundation
import Testing
@testable import IrnBruApp

private func recordingBrew(_ root: URL) throws {
    let brew = root.appendingPathComponent("bin/brew")
    try FileManager.default.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(#"""
    #!/bin/sh
    set -eu
    cd "$(dirname "$0")/.."
    test "$1" = rm && test "$2" = --formula || exit 1
    shift 2
    echo "$*" >> calls
    for name in "$@"; do mv "Cellar/$name" "removed-$name"; done
    """#.utf8).write(to: brew)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
}

private func calls(_ root: URL) throws -> [String] {
    try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8).split(separator: "\n").map(String.init)
}

@Test func cleanupBatchesIndependentLeavesBeforeTheirDependencies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try recordingBrew(root)
    let names = Set((0..<35).map { "tool\($0)" })
    for name in names.union(["shared"]) {
        let dir = root.appendingPathComponent("Cellar/\(name)/1")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let deps = name == "shared" ? [] : [["full_name": "shared"]]
        try JSONSerialization.data(withJSONObject: ["runtime_dependencies": deps])
            .write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    var messages: [String] = []
    let result = try HomebrewCleanup(prefix: root).removeFormulae(names, indirect: ["shared"]) { messages.append($0) }
    #expect(result.removed == names.union(["shared"]))
    #expect(!result.failed)
    let batches = try calls(root)
    #expect(batches.map { $0.split(separator: " ").count } == [32, 3, 1])
    #expect(batches.last == "shared")
    #expect(messages.contains { $0.contains("32 of 36") })
    #expect(messages.last?.contains("shared") == true)
}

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
    try recordingBrew(root)
    let report = try HomebrewCleanup(prefix: root).removeFormulae(["tree", "middle", "shared", "caskdep"])
    #expect(try calls(root) == ["tree"])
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
    test "$1" = rm && test "$2" = --formula || exit 5
    if test "$#" -gt 3; then
      echo "$*" >> batches
      mv Cellar/tool removed
      exit 1
    fi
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
    let report = try cleanup.removeFormulae(packages)
    #expect(report.failed)
    #expect(report.notes.contains { $0.contains("formula is pinned") })
    #expect(report.notes.contains { $0.contains("uninstall failed") })
    #expect(report.removed == ["tool"])
    #expect(try String(contentsOf: root.appendingPathComponent("calls"), encoding: .utf8) == "broken\npinned\n")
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
    try recordingBrew(root)
    let report = try HomebrewCleanup(prefix: root).removeFormulae(["tool"], indirect: discovery.indirectDependencies)
    #expect(try calls(root) == ["tool", "middle", "leaf"])
    #expect(!report.failed)
}

@Test(arguments: ["gcloud-cli", "google-cloud-sdk"])
func migratedGoogleCloudCaskReleasesOnlyUnusedDependencies(token: String) throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    func receipt(_ path: String, _ deps: [String], requested: Bool = false, tap: String? = nil) throws {
        let dir = root.appendingPathComponent(path)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let cask = path.hasPrefix("Caskroom/")
        let rows = deps.map { ["full_name": $0] }
        let fields: [String: Any] = [
            "source": ["tap": tap ?? (cask ? "homebrew/cask" : "homebrew/core")],
            "installed_on_request": requested,
            "runtime_dependencies": cask ? ["formula": rows] as Any : rows
        ]
        try JSONSerialization.data(withJSONObject: fields).write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let brew = root.appendingPathComponent("bin/brew")
    try fm.createDirectory(at: brew.deletingLastPathComponent(), withIntermediateDirectories: true)
    let script = #"""
    #!/bin/sh
    set -eu
    cd "$(dirname "$0")/.."
    test "$HOMEBREW_NO_AUTOREMOVE" = 1
    test "$1" = rm && test "$#" = 3 || exit 1
    echo "$2 $3" >> calls
    case "$2" in
      --cask) test ! -f retain || exit 0; mv "Caskroom/$3" removed-cask ;;
      --formula) mv "Cellar/$3" "removed-$3" ;;
      *) exit 1 ;;
    esac
    """#
    try Data(script.utf8).write(to: brew)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
    let cask = "Caskroom/\(token)/.metadata"
    try receipt(cask, ["python@3.14", "explicit", "shared"])
    try receipt("Caskroom/other/.metadata", ["shared"])
    try receipt("Cellar/python@3.14/1", ["mpdecimal", "sqlite"])
    try receipt("Cellar/mpdecimal/1", [])
    try receipt("Cellar/sqlite/1", [])
    try receipt("Cellar/other/1", ["sqlite"], requested: true)
    try receipt("Cellar/explicit/1", [], requested: true)
    try receipt("Cellar/shared/1", [])
    try receipt("Cellar/unrelated/1", [])
    func scan() -> OnboardingDiscovery { .scan(prefixes: [root.path], paths: []) }
    let original = scan()
    let cleanup = HomebrewCleanup(prefix: root)
    let calls = root.appendingPathComponent("calls")
    let installed: Set<String> = ["gcloud-cli"]
    #expect(original.migratedRacks(in: installed).isEmpty)
    #expect(try cleanup.removeMigrated(["unavailable"], discovery: original, current: scan()).removed.isEmpty)
    try receipt(cask, ["python@3.14"], tap: "vendor/custom")
    let custom = scan()
    #expect(throws: (any Error).self) {
        try cleanup.removeMigrated(installed, discovery: original, current: custom)
    }
    #expect(try cleanup.removeMigrated(installed, discovery: custom, current: custom).removed.isEmpty)
    #expect(!fm.fileExists(atPath: calls.path))

    try receipt(cask, ["python@3.14", "explicit", "shared"])
    let retain = root.appendingPathComponent("retain")
    try Data().write(to: retain)
    let failed = try cleanup.removeMigrated(installed, discovery: original, current: scan())
    #expect(failed.failed)
    #expect(failed.removed.isEmpty)
    #expect(try String(contentsOf: calls, encoding: .utf8) == "--cask \(token)\n")
    try fm.removeItem(at: retain)
    try fm.removeItem(at: calls)
    let result = try cleanup.removeMigrated(installed, discovery: original, current: scan())
    #expect(!result.failed)
    #expect(result.removed == [token, "python@3.14", "mpdecimal"])
    #expect(try String(contentsOf: calls, encoding: .utf8) == "--cask \(token)\n--formula python@3.14\n--formula mpdecimal\n")
}

@Test func cleanupRespectsBuildDependentsAndRemovesOlderKegs() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    for path in ["bin", "Cellar/go/1", "Cellar/cig/1", "Cellar/sqlite/1", "Cellar/sqlite/2"] {
        let dir = root.appendingPathComponent(path)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(#"{"runtime_dependencies":[]}"#.utf8).write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let brew = root.appendingPathComponent("bin/brew")
    try Data(#"""
    #!/bin/sh
    set -eu
    cd "$(dirname "$0")/.."
    test "$1" = rm && test "$2" = --formula && test "$#" = 3 || exit 5
    if test "$3" = go; then
      echo "Error: Refusing to uninstall /opt/homebrew/Cellar/go/1" >&2
      echo "because it is required to build cig, which is currently installed." >&2
      exit 1
    fi
    if test -d Cellar/sqlite/2; then mv Cellar/sqlite/2 newer; else mv Cellar/sqlite older; fi
    """#.utf8).write(to: brew)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: brew.path)
    let cleanup = HomebrewCleanup(prefix: root)
    let report = try cleanup.removeFormulae(["go", "sqlite"])
    #expect(report.removed == ["sqlite"])
    #expect(report.notes == ["Kept go to build cig."])
    #expect(!report.failed)
}

@Test func cleanupKeepsLoginShellAndItsDependencies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    try recordingBrew(root)
    for name in ["bash", "readline", "tree"] {
        let dir = root.appendingPathComponent("Cellar/\(name)/1")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let deps = name == "bash" ? [["full_name": "readline"]] : []
        try JSONSerialization.data(withJSONObject: ["runtime_dependencies": deps])
            .write(to: dir.appendingPathComponent("INSTALL_RECEIPT.json"))
    }
    let shell = root.appendingPathComponent("bin/bash")
    try Data().write(to: root.appendingPathComponent("Cellar/bash/1/bash"))
    try fm.createSymbolicLink(atPath: shell.path, withDestinationPath: "../Cellar/bash/1/bash")
    let result = try HomebrewCleanup(prefix: root).removeFormulae(["bash", "tree"], indirect: ["readline"], loginShell: shell.path)
    #expect(result.removed == ["tree"])
    #expect(result.notes.contains { $0.contains("login shell") })
    #expect(try calls(root) == ["tree"])
}
