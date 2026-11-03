import Foundation
import Testing
import CryptoKit
import Darwin
@testable import AV5Installation

private let payload = Data("reviewed package test bytes".utf8)
private var catalog: Catalog {
    Catalog(digest: SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined(), version: "1.0", size: payload.count)
}
private func fixture(_ test: (URL, InstallationStore) throws -> Void) throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let directory = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("av5-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try InstallationStore(base: directory.appendingPathComponent("managed"), owner: getuid(), catalog: catalog, verify: { _ in })
    try test(directory, store)
}

@Test func installPublishesOnlyVerifiedCompleteGeneration() throws {
    try fixture { root, store in
        #expect(try store.status() == "Not installed")
        #expect(try store.install(payload, digest: catalog.digest) == "Installed · 1.0")
        let command = root.appendingPathComponent("managed/bin/gh")
        #expect(try Data(contentsOf: command) == payload)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "../gh/\(catalog.digest)/gh")
        let attributes = try FileManager.default.attributesOfItem(atPath: command.resolvingSymlinksInPath().path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o555)
    }
}

@Test func substitutedPayloadAndRequestedDigestAreRejected() throws {
    try fixture { root, store in
        #expect(throws: (any Error).self) { try store.install(Data("substituted".utf8), digest: catalog.digest) }
        #expect(throws: (any Error).self) { try store.install(payload, digest: "../../elsewhere") }
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("managed/bin/gh").path))
    }
}

@Test func signatureFailurePublishesNothingAndCleansStaging() throws {
    try fixture { root, _ in
        let store = try InstallationStore(base: root.appendingPathComponent("managed"), owner: getuid(), catalog: catalog, verify: { _ in
            throw InstallError.message("Wrong signer")
        })
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("managed/gh").path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("managed/bin/gh").path))
    }
}

@Test func commandConflictDoesNotOverwriteExistingFile() throws {
    try fixture { root, store in
        _ = try store.status()
        let bin = root.appendingPathComponent("managed/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let command = bin.appendingPathComponent("gh")
        try Data("existing command".utf8).write(to: command)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
        #expect(try String(contentsOf: command, encoding: .utf8) == "existing command")
    }
}

@Test func symlinkedDirectoryCannotRedirectPublication() throws {
    try fixture { root, store in
        let external = root.appendingPathComponent("external")
        try FileManager.default.createDirectory(at: external, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("managed/gh"), withDestinationURL: external)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: external.path).isEmpty)
    }
}

@Test func writablePackageDirectoryIsRejected() throws {
    try fixture { root, store in
        let gh = root.appendingPathComponent("managed/gh")
        try FileManager.default.createDirectory(at: gh, withIntermediateDirectories: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: gh.path)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
    }
}

@Test func existingGenerationIsNeverReplaced() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
    }
}

@Test func removalIsDisabledWithoutChangingFilesOrModes() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        #expect(throws: (any Error).self) { try store.remove(digest: catalog.digest) }
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("managed/gh/\(catalog.digest)/gh").path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o555)
    }
}

@Test func lockExcludesAnotherInstaller() throws {
    try fixture { root, store in
        let path = root.appendingPathComponent("managed/.installer-lock").path
        let fd = open(path, O_RDWR | O_CREAT, 0o600)
        #expect(fd >= 0)
        defer { close(fd) }
        #expect(flock(fd, LOCK_EX | LOCK_NB) == 0)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
    }
}

@Test func unsignedArtifactFailsRealSignatureValidation() throws {
    try fixture { root, _ in
        let artifact = root.appendingPathComponent("unsigned")
        try payload.write(to: artifact)
        #expect(throws: (any Error).self) { try Catalog.verifySignature(at: artifact) }
    }
}

@Test func interruptedPublicationCanResumeWithoutReplacingExecutable() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let command = root.appendingPathComponent("managed/bin/gh")
        try FileManager.default.removeItem(at: command)
        #expect(try store.status() == "Not installed")
        #expect(try store.install(payload, digest: catalog.digest) == "Installed · 1.0")
        #expect(try store.status() == "Installed · 1.0")
    }
}

@Test func corruptOrWritableGenerationCannotBeReportedOrRepublished() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let file = root.appendingPathComponent("managed/gh/\(catalog.digest)/gh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        #expect(throws: (any Error).self) { try store.status() }
        try Data(repeating: 0, count: payload.count).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: file.path)
        try FileManager.default.removeItem(at: root.appendingPathComponent("managed/bin/gh"))
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
    }
}

@Test func extendedACLIsRejectedEvenWithSafeUnixModes() throws {
    try fixture { root, store in
        let gh = root.appendingPathComponent("managed/gh")
        try FileManager.default.createDirectory(at: gh, withIntermediateDirectories: false)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/chmod")
        process.arguments = ["+a", "everyone allow write,add_file,add_subdirectory", gh.path]
        try process.run(); process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
    }
}

@Test func builtCatalogArtifactHasExpectedDigestAndHardenedSignature() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let artifact = repo.appendingPathComponent("build/catalog/gh")
    let data = try Data(contentsOf: artifact)
    try Catalog.current.validate(data, requestedDigest: Catalog.current.digest)
    try Catalog.verifySignature(at: artifact)
}
