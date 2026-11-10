import Foundation
import Darwin
import Testing
import Synchronization
@testable import AV5Installation

private func jqFixture(_ action: (URL, InstallationStore, URL, Data, String) throws -> Void) throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let temp = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("jq-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temp) }
    let source = temp.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: source.appendingPathComponent("lib"), withIntermediateDirectories: true)
    let bytes = Data("test binary".utf8)
    try bytes.write(to: source.appendingPathComponent("jq"))
    try bytes.write(to: source.appendingPathComponent("lib/library"))
    let files = ["jq", "lib/library"].map { ["path": $0, "digest": TreeManifest.hash(bytes), "size": bytes.count, "native": true, "executable": true] as [String: Any] }
    let data = try JSONSerialization.data(withJSONObject: ["format": 1, "version": "1.8.2", "files": files])
    let store = try InstallationStore(base: temp.appendingPathComponent("managed"), owner: getuid(), catalog: .current, verify: { _ in })
    try action(temp, store, source, data, TreeManifest.hash(data))
}

@Test func jqPublishesCompleteProtectedClosureAndRefusesReplacement() throws {
    try jqFixture { root, store, source, data, digest in
        _ = try store.installJQ(source: source, data: data, digest: digest)
        #expect(try store.jqState().installed?.digest == digest)
        #expect(throws: (any Error).self) { try store.installJQ(source: source, data: data, digest: digest) }
        let library = root.appendingPathComponent("managed/bottles/\(digest)/lib/library")
        #expect((try FileManager.default.attributesOfItem(atPath: library.path)[.posixPermissions] as? NSNumber)?.intValue == 0o555)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: library.path)
        #expect(throws: (any Error).self) { try store.jqState() }
    }
}
@Test func jqRejectsSubstitutionAndRetriesIncompletePublication() throws {
    try jqFixture { _, store, source, data, digest in
        try Data("tampered".utf8).write(to: source.appendingPathComponent("lib/library"))
        #expect(throws: (any Error).self) { try store.installJQ(source: source, data: data, digest: digest) }
        let state = try store.jqState()
        #expect(state.installed == nil)
        try Data("test binary".utf8).write(to: source.appendingPathComponent("lib/library"))
        _ = try store.installJQ(source: source, data: data, digest: digest)
        #expect(try store.jqState().installed?.digest == digest)
    }
}
@Test func jqRejectsEscapesAndCommandConflicts() throws {
    try jqFixture { root, store, source, data, digest in
        let library = source.appendingPathComponent("lib/library")
        try FileManager.default.removeItem(at: library)
        try FileManager.default.createSymbolicLink(at: library, withDestinationURL: source.appendingPathComponent("jq"))
        #expect(throws: (any Error).self) { try store.installJQ(source: source, data: data, digest: digest) }
        try FileManager.default.removeItem(at: library)
        try Data("test binary".utf8).write(to: library)
        let command = root.appendingPathComponent("managed/bin/jq")
        try Data("existing".utf8).write(to: command)
        #expect(throws: (any Error).self) { try store.installJQ(source: source, data: data, digest: digest) }
        #expect(try String(contentsOf: command, encoding: .utf8) == "existing")
    }
}
@Test func jqPublicAPIRejectsUnreviewedCandidates() throws {
    try jqFixture { _, store, source, data, digest in
        #expect(throws: (any Error).self) { try store.installJQ(source: source, manifest: data, candidate: digest) }
        #expect(throws: (any Error).self) { try store.installJQ(source: source, manifest: data, candidate: JQCatalog.digest) }
        let state = try store.jqState()
        #expect(state.installed == nil)
    }
}

@Test func jqReusesVerifiedGenerationAfterInterruptedActivation() throws {
    try jqFixture { root, store, source, data, digest in
        _ = try store.installJQ(source: source, data: data, digest: digest)
        let generation = root.appendingPathComponent("managed/bottles/\(digest)")
        let before = try FileManager.default.attributesOfItem(atPath: generation.path)[.systemFileNumber] as? NSNumber
        // Model a crash after generation publication but before command activation.
        try FileManager.default.removeItem(at: root.appendingPathComponent("managed/bin/jq"))
        _ = try store.installJQ(source: source, data: data, digest: digest)
        let after = try FileManager.default.attributesOfItem(atPath: generation.path)[.systemFileNumber] as? NSNumber
        #expect(before == after)
        #expect(try store.jqState().installed?.digest == digest)
    }
}

private struct ConcurrentJQStore: @unchecked Sendable { let value: InstallationStore }
@Test func concurrentJQInstallsActivateOnlyOnce() throws {
    try jqFixture { root, store, source, data, digest in
        let other = try InstallationStore(base: root.appendingPathComponent("managed"), owner: getuid(), catalog: .current, verify: { _ in })
        let stores = [ConcurrentJQStore(value: store), ConcurrentJQStore(value: other)]
        let results = Synchronization.Mutex<[Bool]>([])
        DispatchQueue.concurrentPerform(iterations: 2) { index in
            let success = (try? stores[index].value.installJQ(source: source, data: data, digest: digest)) != nil
            results.withLock { $0.append(success) }
        }
        #expect(results.withLock { $0.filter { $0 }.count } == 1)
        #expect(try store.jqState().installed?.digest == digest)
    }
}
