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
    let files: [[String: Any]] = [
        ["path": "aws", "digest": TreeManifest.hash(aws), "size": aws.count, "executable": true, "native": true],
        ["path": "data/model.json", "digest": TreeManifest.hash(resource), "size": resource.count, "executable": false, "native": false]
    ]
    let data = try JSONSerialization.data(withJSONObject: ["format": 1, "version": "2.39.3", "files": files])
    let nextData = try JSONSerialization.data(withJSONObject: ["format": 1, "version": AWSCatalog.version, "files": files])
    let nextDigest = TreeManifest.hash(nextData)
    let nextManifest = try TreeManifest.decode(nextData, digest: nextDigest)
    let environment = ProcessInfo.processInfo.environment
    let bundled = URL(fileURLWithPath: environment["IRNBRU_AWS_LAUNCHER"] ?? "/Applications/IrnBru.app/Contents/Resources/Isotopes/IrnBruAWS")
    let launcher = try Data(contentsOf: environment["IRNBRU_PREVIOUS_AWS_LAUNCHER"].map { URL(fileURLWithPath: $0) } ?? bundled)
    let priorVersion = AWSLauncherPin.version - 1
    let generation = AWSCatalog.combinedDigest(manifest: TreeManifest.hash(data), launcher: TreeManifest.hash(launcher))
    let digest = TreeManifest.hash(data), manifest = try TreeManifest.decode(data, digest: digest)
    let store = try InstallationStore(base: base.appendingPathComponent("managed"), owner: getuid(), catalog: .current, verify: { _ in })
    try Data("tampered".utf8).write(to: inputs.appendingPathComponent("data/model.json"))
    #expect(throws: (any Error).self) { try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, launcherVersion: priorVersion, previous: nil, isRunning: { _ in false }) }
    #expect(try store.awsState().installed == nil)
    try resource.write(to: inputs.appendingPathComponent("data/model.json"))
    _ = try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, launcherVersion: priorVersion, previous: nil, isRunning: { _ in false })
    #expect(try store.awsState().installed?.digest == generation)
    #expect(throws: (any Error).self) { try store.refreshAWSLauncher({ Data("unsigned".utf8) }, isRunning: { _ in false }) }
    #expect(try store.awsState().installed?.digest == generation)
    let command = base.appendingPathComponent("managed/bin/aws")
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "../pkg/awscli/\(manifest.version)/bin/aws")
    // A bad launcher must never activate an otherwise valid vendor distribution.
    #expect(throws: (any Error).self) {
        try store.publishAWS(source: inputs, data: nextData, manifest: nextManifest, digest: nextDigest, launcher: Data("unsigned".utf8), previous: generation, isRunning: { _ in false })
    }
    #expect(try store.awsState().installed?.digest == generation)
    #expect(try Data(contentsOf: base.appendingPathComponent("managed/pkg/awscli/\(manifest.version)/bin/aws")) == launcher)
    let installed = base.appendingPathComponent("managed/pkg/awscli/\(manifest.version)/vendor/data/model.json")
    let next = AWSCatalog.combinedDigest(manifest: nextDigest, launcher: TreeManifest.hash(launcher))
    #expect(try store.awsState().updateAvailable)
    _ = try store.publishAWS(source: inputs, data: nextData, manifest: nextManifest, digest: nextDigest,
                             launcher: launcher, launcherVersion: priorVersion, previous: generation, isRunning: { _ in false })
    #expect(try store.awsState().installed?.digest == next)
    #expect(try store.awsState().installed?.version == AWSCatalog.version)
    #expect(try !store.awsState().updateAvailable)
    let activeDirectory = nextManifest.version
    let directory = base.appendingPathComponent("managed/pkg/awscli/\(activeDirectory)")
    let executable = directory.appendingPathComponent("bin/aws")
    let vendor = directory.appendingPathComponent("vendor/aws")
    let model = directory.appendingPathComponent("vendor/data/model.json")
    func inode(_ url: URL) throws -> NSNumber {
        try #require(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)
    }
    let original = try [command, vendor, model, directory].map(inode)
    let oldLauncher = try inode(executable)
    let current = try Data(contentsOf: bundled)
    let refreshed = AWSCatalog.combinedDigest(manifest: nextDigest, launcher: TreeManifest.hash(current))
    try store.refreshAWSLauncher({ current }, isRunning: { _ in true })
    #expect(try inode(executable) == oldLauncher)
    try store.refreshAWSLauncher({ current }, isRunning: { _ in false })
    let state = try store.awsState()
    #expect(state.installed?.digest == refreshed)
    #expect(state.installed?.version == nextManifest.version)
    #expect(!state.updateAvailable)
    #expect(try Data(contentsOf: executable) == current)
    #expect(try [command, vendor, model, directory].map(inode) == original)
    let updatedLauncher = try inode(executable)
    #expect(updatedLauncher != oldLauncher)
    try store.refreshAWSLauncher({ throw InstallError.message("Unexpected launcher read") }, isRunning: { _ in false })
    #expect(try inode(executable) == updatedLauncher)
    #expect(try Data(contentsOf: installed) == resource)
    let removal = try store.removalPlan(["aws", "awscli"])
    #expect(removal.items.count == 1)
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    #expect(try store.awsState().installed == nil)
    let removed = base.appendingPathComponent("managed/pkg/awscli/\(activeDirectory)/vendor/data/model.json")
    #expect(!FileManager.default.fileExists(atPath: removed.path))
    _ = try store.publishAWS(source: inputs, data: data, manifest: manifest, digest: digest, launcher: launcher, launcherVersion: priorVersion, previous: nil, isRunning: { _ in false })
    #expect(try store.awsState().installed?.digest == generation)
    let mode = try FileManager.default.attributesOfItem(atPath: installed.path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o444)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: installed.path)
    #expect(throws: (any Error).self) { try store.awsState() }
}

@Test func awsLauncherRefreshSkipsMissingAndUnmanagedAWS() throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("irnbru-aws-refresh-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let unexpectedLauncher = { () throws -> Data in throw InstallError.message("Unexpected launcher read") }
    try store.refreshAWSLauncher(unexpectedLauncher, isRunning: { _ in false })
    let command = base.appendingPathComponent("bin/aws")
    try FileManager.default.createSymbolicLink(atPath: command.path, withDestinationPath: "/usr/local/bin/aws")
    try store.refreshAWSLauncher(unexpectedLauncher, isRunning: { _ in false })
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "/usr/local/bin/aws")
    #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("pkg/awscli").path))
}

@Test func awsUpdateIdentityIncludesTheCredentialLauncher() {
    #expect(AWSCatalog.combinedDigest(manifest: "same-vendor", launcher: "old") != AWSCatalog.combinedDigest(manifest: "same-vendor", launcher: "new"))
}

@Test func awsUpdatesFollowTheVendorVersion() {
    let installed = Catalog(digest: "old", version: "2.39.3", size: 1)
    let rebuilt = Catalog(digest: "rebuilt", version: "2.39.3", size: 1)
    let vendorUpdate = Catalog(digest: "vendor", version: "2.39.4", size: 1)
    let downgrade = Catalog(digest: "older", version: "2.39.2", size: 1)
    #expect(!InstallationState(installed: installed, candidate: rebuilt, requiresNewerVersion: true).updateAvailable)
    #expect(InstallationState(installed: installed, candidate: vendorUpdate, requiresNewerVersion: true).automaticEligible)
    #expect(!InstallationState(installed: installed, candidate: downgrade, requiresNewerVersion: true).updateAvailable)
}

@Test(arguments: [AWSLauncherPin.version, AWSLauncherPin.version + 1])
func awsRefreshKeepsSameOrNewerComponentDespiteDifferentDigest(version: Int) throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let base = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("irnbru-aws-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let directory = base.appendingPathComponent("pkg/awscli/2.39.3")
    try FileManager.default.createDirectory(at: directory.appendingPathComponent("bin"), withIntermediateDirectories: true)
    let launcher = Data("different build".utf8)
    let receipt = try JSONSerialization.data(withJSONObject: [
        "format": 1, "manifest": try treeData().base64EncodedString(),
        "launcherDigest": TreeManifest.hash(launcher), "launcherVersion": version
    ])
    let executable = directory.appendingPathComponent("bin/aws")
    try launcher.write(to: executable)
    let record = directory.appendingPathComponent("receipt.json")
    try receipt.write(to: record)
    try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: record.path)
    try FileManager.default.createDirectory(at: base.appendingPathComponent("bin"), withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(atPath: base.appendingPathComponent("bin/aws").path,
                                              withDestinationPath: "../pkg/awscli/2.39.3/bin/aws")
    try store.refreshAWSLauncher({ throw InstallError.message("Unexpected launcher read") },
                                 isRunning: { _ in throw InstallError.message("Unexpected process check") })
    #expect(try Data(contentsOf: executable) == launcher)
}
