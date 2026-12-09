import Foundation
import Darwin
import Testing
@testable import IrnBruInstallation

private func treeData(path: String = "aws", extra: [[String: Any]] = []) throws -> Data {
    try JSONSerialization.data(withJSONObject: ["format": 1, "version": "2.39.3", "files": [
        ["path": path, "digest": String(repeating: "a", count: 64), "size": 1, "native": true, "executable": true]
    ] + extra])
}
@Test func treeManifestRejectsSubstitutionAndUnsafePaths() throws {
    let valid = try treeData()
    #expect(try TreeManifest.decode(valid, digest: TreeManifest.hash(valid)).files.count == 1)
    #expect(throws: (any Error).self) { try TreeManifest.decode(valid, digest: String(repeating: "b", count: 64)) }
    for path in ["../aws", "/aws", "a/../aws", "a//aws", "a/./aws", "aws\n", "receipt.json"] {
        let data = try treeData(path: path)
        #expect(throws: (any Error).self) { try TreeManifest.decode(data, digest: TreeManifest.hash(data)) }
    }
}
@Test func treeManifestRejectsDuplicateAndConflictingEntries() throws {
    for path in ["aws", "aws/child"] {
        let data = try treeData(extra: [["path": path, "digest": String(repeating: "a", count: 64), "size": 1, "native": false, "executable": false]])
        #expect(throws: (any Error).self) { try TreeManifest.decode(data, digest: TreeManifest.hash(data)) }
    }
}
@Test func reviewedAWSDistributionHasCompleteNativeAndResourceManifest() throws {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Build/catalog/aws-manifest.json")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let manifest = try TreeManifest.decode(Data(contentsOf: url), digest: AWSCatalog.manifestDigest)
    #expect(manifest.files.count > 1000)
    #expect(manifest.files.contains { $0.native })
    #expect(manifest.files.contains { !$0.native && !$0.executable })
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_AWS_PAYLOAD"] != nil))
func vendorTreePublicationProtectsResourcesAndRejectsSubstitution() throws {
    let source = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_AWS_PAYLOAD"]))
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("irnbru-aws-store-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: base) }
    let inputs = base.appendingPathComponent("source")
    try FileManager.default.createDirectory(at: inputs.appendingPathComponent("data"), withIntermediateDirectories: true)
    let aws = try Data(contentsOf: source.appendingPathComponent("aws"))
    try aws.write(to: inputs.appendingPathComponent("aws"))
    let resource = Data("reviewed service model".utf8)
    try resource.write(to: inputs.appendingPathComponent("data/model.json"))
    let data = try JSONSerialization.data(withJSONObject: ["format": 1, "version": "2.39.3", "files": [
        ["path": "aws", "digest": TreeManifest.hash(aws), "size": aws.count, "executable": true, "native": true],
        ["path": "data/model.json", "digest": TreeManifest.hash(resource), "size": resource.count, "executable": false, "native": false]
    ]])
    let launcher = try Data(contentsOf: URL(fileURLWithPath: "/Applications/IrnBru.app/Contents/Resources/Isotopes/IrnBruAWS"))
    let generation = AWSCatalog.combinedDigest(manifest: TreeManifest.hash(data), launcher: TreeManifest.hash(launcher))
    let digest = TreeManifest.hash(data), manifest = try TreeManifest.decode(data, digest: digest)
    let store = try InstallationStore(base: base.appendingPathComponent("managed"), owner: getuid(), catalog: .current, verify: { _ in })
    try Data("tampered".utf8).write(to: inputs.appendingPathComponent("data/model.json"))
    #expect(throws: (any Error).self) { try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, previous: nil, isRunning: { false }) }
    #expect(try store.awsState().installed == nil)
    try resource.write(to: inputs.appendingPathComponent("data/model.json"))
    _ = try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, previous: nil, isRunning: { false })
    #expect(try store.awsState().installed?.digest == generation)
    let command = base.appendingPathComponent("managed/bin/aws")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "../pkg/awscli/\(generation)/bin/aws")
    // A bad launcher must never activate an otherwise valid vendor distribution.
    #expect(throws: (any Error).self) {
        try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: Data("unsigned".utf8), previous: generation, isRunning: { false })
    }
    #expect(try store.awsState().installed?.digest == generation)
    #expect(try Data(contentsOf: base.appendingPathComponent("managed/pkg/awscli/\(generation)/bin/aws")) == launcher)
    let installed = base.appendingPathComponent("managed/pkg/awscli/\(generation)/vendor/data/model.json")
    let nextVersion = AWSCatalog.launcherVersion
    let next = AWSCatalog.combinedDigest(manifest: digest, launcher: TreeManifest.hash(launcher), launcherVersion: nextVersion)
    #expect(try store.awsState().componentOnlyUpdate)
    _ = try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher,
                             launcherVersion: nextVersion, previous: generation, isRunning: { false })
    #expect(try store.awsState().installed?.digest == next)
    #expect(try store.awsState().installed?.componentVersion == nextVersion)
    #expect(try !store.awsState().updateAvailable)
    let removal = try store.removalPlan(["aws", "awscli"])
    #expect(removal.items.count == 1)
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    #expect(try store.awsState().installed == nil)
    let removed = base.appendingPathComponent("managed/pkg/awscli/\(next)/vendor/data/model.json")
    #expect(!FileManager.default.fileExists(atPath: removed.path))
    _ = try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, previous: nil, isRunning: { false })
    #expect(try store.awsState().installed?.digest == generation)
    let mode = try FileManager.default.attributesOfItem(atPath: installed.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o444)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: installed.path)
    #expect(throws: (any Error).self) { try store.awsState() }
}

@Test func awsUpdateIdentityIncludesTheCredentialLauncher() {
    #expect(AWSCatalog.combinedDigest(manifest: "same-vendor", launcher: "old") != AWSCatalog.combinedDigest(manifest: "same-vendor", launcher: "new"))
}


@Test func awsLauncherUpdatesUseVersionsInsteadOfDigests() {
    let installed = Catalog(digest: "old", version: "2.39.3", size: 1, componentVersion: 3)
    let rebuilt = Catalog(digest: "rebuilt", version: "2.39.3", size: 1, componentVersion: 3)
    let bumped = Catalog(digest: "bumped", version: "2.39.3", size: 1, componentVersion: 4)
    let vendorUpdate = Catalog(digest: "vendor", version: "2.39.4", size: 1, componentVersion: 3)
    let downgrade = Catalog(digest: "older", version: "2.39.2", size: 1, componentVersion: 4)
    #expect(!InstallationState(installed: installed, candidate: rebuilt).updateAvailable)
    #expect(InstallationState(installed: installed, candidate: bumped).componentOnlyUpdate)
    #expect(!InstallationState(installed: bumped, candidate: bumped).updateAvailable)
    #expect(InstallationState(installed: installed, candidate: vendorUpdate).automaticEligible)
    #expect(!InstallationState(installed: installed, candidate: downgrade).updateAvailable)
}
