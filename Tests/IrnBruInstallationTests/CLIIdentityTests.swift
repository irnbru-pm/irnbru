import Foundation
import Testing
import Darwin
@testable import IrnBruInstallation

@Test func installedScriptRunnerRequiresProtectedExactGenerationBytes() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let root = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let data = Data("signed runner fixture".utf8), digest = TreeManifest.hash(data)
    let catalog = Catalog(digest: digest, version: "1.0", size: data.count)
    let store = try InstallationStore(base: root, owner: getuid(), catalog: catalog, verify: { _ in })
    let generation = root.appendingPathComponent("pkg/bru/" + digest)
    try FileManager.default.createDirectory(at: generation, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
    let file = generation.appendingPathComponent("bru")
    try data.write(to: file)
    #expect(chmod(file.path, 0o555) == 0)
    try store.validateCLIExecutable(digest: digest)
    #expect(chmod(file.path, 0o755) == 0)
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    try Data("substituted runner".utf8).write(to: file)
    #expect(chmod(file.path, 0o555) == 0)
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: URL(fileURLWithPath: "/bin/sh"))
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: digest) }
    #expect(throws: (any Error).self) { try store.validateCLIExecutable(digest: "../escape") }
    for path in ["/tmp/bru", "/opt/bru/bin/bru", "/opt/bru/pkg/bru/invalid/bru", "/opt/bru/pkg/bru/" + digest + "/../bru"] {
        #expect(throws: (any Error).self) { try InstallationStore.validateCLIExecutable(path) }
    }
}
