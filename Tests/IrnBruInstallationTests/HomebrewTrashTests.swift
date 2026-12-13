import Foundation
import Testing
@testable import IrnBruInstallation

@Test func homebrewTrashPreservesExistingItemsAndRejectsChangedSource() throws {
    let fm = FileManager.default
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent(UUID().uuidString)
    defer { try? fm.removeItem(at: root) }
    let parent = root.appendingPathComponent("opt")
    let source = parent.appendingPathComponent("homebrew")
    let trash = root.appendingPathComponent(".Trash")
    try fm.createDirectory(at: source.appendingPathComponent("bin"), withIntermediateDirectories: true)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
    try Data("fixture".utf8).write(to: source.appendingPathComponent("bin/brew"))
    try fm.createDirectory(at: trash, withIntermediateDirectories: true)
    let existing = trash.appendingPathComponent("homebrew")
    try Data("older".utf8).write(to: existing)
    let inode = try #require(fm.attributesOfItem(atPath: source.path)[.systemFileNumber] as? UInt64)
    func move(_ expected: UInt64) throws {
        try HomebrewTrash.move(parent: parent.path, home: root.path, uid: getuid(), expectedInode: expected)
    }
    #expect(throws: InstallError.self) { try move(inode + 1) }
    try move(inode)
    #expect(!fm.fileExists(atPath: source.path))
    #expect(try Data(contentsOf: existing) == Data("older".utf8))
    let items = try fm.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
    let moved = try #require(items.first { $0.lastPathComponent.hasPrefix("homebrew ") })
    #expect(try Data(contentsOf: moved.appendingPathComponent("bin/brew")) == Data("fixture".utf8))
}
