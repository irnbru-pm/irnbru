import Foundation
import Testing
@testable import IrnBruApp

@Test func partialCleanupKeepsSharedDependenciesAndRemovesOnlyMigratedLinks() throws {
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
    let bin = try directory("bin")
    for name in ["tree", "shared"] {
        try fm.createSymbolicLink(atPath: bin.appendingPathComponent(name).path, withDestinationPath: "../Cellar/\(name)/1")
    }
    let trash = try directory("Trash")
    let notes = try HomebrewCleanup(prefix: root).moveFormulae(["tree", "middle", "shared", "caskdep"]) { url in
        try fm.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
    }
    #expect(try fm.contentsOfDirectory(atPath: trash.path) == ["tree"])
    #expect(try fm.contentsOfDirectory(atPath: bin.path) == ["shared"])
    #expect(notes.contains("Kept caskdep for unsupported."))
    #expect(notes.contains("Kept shared for middle."))
    #expect(notes.contains("Kept middle for skipped."))
}
