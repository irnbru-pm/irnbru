import Foundation
import Testing
import CryptoKit
import Darwin
@testable import IrnBruInstallation

private let payload = Data("reviewed package test bytes".utf8)
private var catalog: Catalog {
    Catalog(digest: SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined(), version: "1.0", size: payload.count)
}
private func fixture(_ test: (URL, InstallationStore) throws -> Void) throws {
    let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
    defer { free(resolved) }
    let directory = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent("irnbru-test-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try InstallationStore(base: directory.appendingPathComponent("managed"), owner: getuid(), catalog: catalog, verify: { _ in })
    try test(directory, store)
}

@Test func installPublishesOnlyVerifiedCompleteGeneration() throws {
    try fixture { root, store in
        #expect(try store.status() == "Not installed")
        #expect(try store.install(payload, digest: catalog.digest) == "Installed · 1.0")
        #expect(try store.state().installedAt != nil)
        let command = root.appendingPathComponent("managed/bin/gh")
        #expect(try Data(contentsOf: command) == payload)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: command.path) == "../pkg/gh/\(catalog.version)/gh")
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
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("managed/pkg/gh").path).isEmpty)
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
        try FileManager.default.createDirectory(at: root.appendingPathComponent("managed/pkg"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("managed/pkg/gh"), withDestinationURL: external)
        #expect(throws: (any Error).self) { try store.install(payload, digest: catalog.digest) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: external.path).isEmpty)
    }
}

@Test func writablePackageDirectoryIsRejected() throws {
    try fixture { root, store in
        let gh = root.appendingPathComponent("managed/pkg/gh")
        try FileManager.default.createDirectory(at: gh, withIntermediateDirectories: true)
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

@Test func unchangedUpdateRefusedWithoutChangingFilesOrModes() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        #expect(throws: (any Error).self) { try store.update(payload, digest: catalog.digest, replacing: catalog.digest) { _ in false } }
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
        let attributes = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent("managed/pkg/gh/\(catalog.version)/gh").path)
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
        let file = root.appendingPathComponent("managed/pkg/gh/\(catalog.version)/gh")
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
        let gh = root.appendingPathComponent("managed/pkg/gh")
        try FileManager.default.createDirectory(at: gh, withIntermediateDirectories: true)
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
    let artifact = repo.appendingPathComponent("Build/catalog/gh")
    let data = try Data(contentsOf: artifact)
    try Catalog.current.validate(data, requestedDigest: Catalog.current.digest)
    try Catalog.verifySignature(at: artifact)
}

private let nextPayload = Data("next reviewed complete package".utf8)
private var nextCatalog: Catalog {
    Catalog(digest: SHA256.hash(data: nextPayload).map { String(format: "%02x", $0) }.joined(), version: "1.1.0", size: nextPayload.count)
}
private func updater(_ root: URL) throws -> InstallationStore {
    try InstallationStore(base: root.appendingPathComponent("managed"), owner: getuid(), catalog: nextCatalog, verify: { _ in })
}

@Test func updateSwitchesCommandAndRetainsOriginalGenerationAndReceipt() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let old = root.appendingPathComponent("managed/pkg/gh/\(catalog.version)")
        let receipt = try Data(contentsOf: old.appendingPathComponent("receipt.json"))
        let update = try updater(root)
        #expect(try update.state().installed == catalog)
        _ = try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in false })
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == nextPayload)
        #expect(try Data(contentsOf: old.appendingPathComponent("gh")) == payload)
        #expect(try Data(contentsOf: old.appendingPathComponent("receipt.json")) == receipt)
        // Older observers can still inspect the active protected receipt.
        #expect(try store.state().installed == nextCatalog)
    }
}

@Test func observedRunningToolDefersWithoutReplacingAnything() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let update = try updater(root)
        #expect(throws: (any Error).self) {
            try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in true })
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("managed/pkg/gh/\(nextCatalog.version)").path))
    }
}

@Test func lateDeferralPreservesPublishedCandidateForRetry() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let update = try updater(root)
        var scans = 0
        #expect(throws: (any Error).self) {
            try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in scans += 1; return scans > 1 })
        }
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/pkg/gh/\(nextCatalog.version)/gh")) == nextPayload)
        _ = try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in false })
        #expect(try update.state().installed == nextCatalog)
    }
}

@Test func staleUpdateAndForeignCommandCannotBeReplaced() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let update = try updater(root)
        #expect(throws: (any Error).self) {
            try update.update(nextPayload, digest: nextCatalog.digest, replacing: String(repeating: "a", count: 64), isRunning: { _ in false })
        }
        let link = root.appendingPathComponent("managed/bin/gh")
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/bin/sh")
        #expect(throws: (any Error).self) {
            try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in false })
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "/bin/sh")
    }
}

@Test func invalidReceiptFormatAndWritableReceiptFailClosed() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let receipt = root.appendingPathComponent("managed/pkg/gh/\(catalog.version)/receipt.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: receipt.path)
        #expect(throws: (any Error).self) { try store.state() }
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: receipt)) as? [String: Any])
        json["format"] = 2
        try JSONSerialization.data(withJSONObject: json).write(to: receipt)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: receipt.path)
        #expect(throws: (any Error).self) { try store.state() }
    }
}

@Test func automaticUpdatesExcludeMajorsDowngradesRebuildsAndUnknownVersions() {
    func eligible(_ old: String, _ new: String) -> Bool {
        InstallationState(installed: Catalog(digest: "old", version: old, size: 1), candidate: Catalog(digest: "new", version: new, size: 1)).automaticEligible
    }
    #expect(eligible("v2.103.3", "v2.103.4"))
    #expect(eligible("2.103.3", "2.104.0"))
    #expect(!eligible("2.103.3", "3.0.0"))
    #expect(!eligible("2.103.3", "2.103.3"))
    #expect(!eligible("2.103.3", "2.103.2"))
    #expect(!eligible("2.103.3", "2.104.0-beta.1"))
    #expect(!eligible("2.103.3", "02.104.0"))
    #expect(!eligible("2.103", "2.104.0"))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_UPDATE_FIXTURES"] != nil))
func signedRunningGenerationSurvivesRacingActivation() throws {
    let fixtures = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["IRNBRU_UPDATE_FIXTURES"]))
    let oldData = try Data(contentsOf: fixtures.appendingPathComponent("old"))
    let newData = try Data(contentsOf: fixtures.appendingPathComponent("new"))
    func entry(_ data: Data, _ version: String) -> Catalog {
        Catalog(digest: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), version: version, size: data.count)
    }
    let oldCatalog = entry(oldData, "1.0.0"), newCatalog = entry(newData, "1.0.1")
    try fixture { root, _ in
        let base = root.appendingPathComponent("signed")
        let old = try InstallationStore(base: base, owner: getuid(), catalog: oldCatalog, verify: Catalog.verifySignature)
        _ = try old.install(oldData, digest: oldCatalog.digest)
        let command = base.appendingPathComponent("bin/gh")
        let child = Process(), input = Pipe(), output = Pipe()
        child.executableURL = command; child.arguments = ["wait"]
        child.standardInput = input; child.standardOutput = output
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        #expect(output.fileHandleForReading.availableData == Data("old\n".utf8))
        let next = try InstallationStore(base: base, owner: getuid(), catalog: newCatalog, verify: Catalog.verifySignature)
        // Deliberately model a process scan that missed the running executable.
        _ = try next.update(newData, digest: newCatalog.digest, replacing: oldCatalog.digest, isRunning: { _ in false })
        try input.fileHandleForWriting.write(contentsOf: Data("\n".utf8))
        child.waitUntilExit()
        #expect(child.terminationStatus == 0)
        #expect(try output.fileHandleForReading.readToEnd() == Data("old\n".utf8))
        for (url, expected) in [(command, "new\n"), (base.appendingPathComponent("pkg/gh/\(oldCatalog.version)/gh"), "old\n")] {
            let p = Process(), pipe = Pipe(); p.executableURL = url; p.standardOutput = pipe
            try p.run(); p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            #expect(try pipe.fileHandleForReading.readToEnd() == Data(expected.utf8))
        }
        #expect(try Data(contentsOf: base.appendingPathComponent("pkg/gh/\(oldCatalog.version)/gh")) == oldData)
    }
}

@Test func automaticUpdateDefaultsRequireAuthenticationOnlyWhenEnabling() {
    let off = UpdatePreferences()
    #expect(!off.ghAutomatic)
    let global = UpdatePreferences(automaticDefault: true)
    #expect(global.ghAutomatic)
    #expect(global.requiresAuthentication(replacing: off))
    let local = UpdatePreferences(ghOverride: true)
    #expect(local.requiresAuthentication(replacing: off))
    #expect(!off.requiresAuthentication(replacing: global))
    let overrideOff = UpdatePreferences(automaticDefault: true, ghOverride: false)
    #expect(!overrideOff.ghAutomatic)
    #expect(global.requiresAuthentication(replacing: overrideOff))
    #expect(!overrideOff.requiresAuthentication(replacing: global))
}

@Test func rejectedUpdatePreservesActiveGeneration() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let update = try InstallationStore(base: root.appendingPathComponent("managed"), owner: getuid(), catalog: nextCatalog, verify: { _ in throw InstallError.message("Rejected signature") })
        #expect(throws: (any Error).self) {
            try update.update(nextPayload, digest: nextCatalog.digest, replacing: catalog.digest, isRunning: { _ in false })
        }
        #expect(try store.state().installed == catalog)
        #expect(try Data(contentsOf: root.appendingPathComponent("managed/bin/gh")) == payload)
    }
}

@Test func reviewedGHUninstallDeletesGenerationAndReinstalls() throws {
    try fixture { root, store in
        _ = try store.install(payload, digest: catalog.digest)
        let plan = try store.removalPlan(["gh"])
        #expect(plan.items.count == 1)
        _ = try store.uninstall(plan, connected: { true }, isRunning: { _ in false })
        #expect(try store.state().installed == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("managed/pkg/gh/\(catalog.version)").path))
        _ = try store.install(payload, digest: catalog.digest)
        #expect(try store.state().installed == catalog)
    }
}

@Test(arguments: SignedCLIPackage.allCases) func cloudArtifactPublicationAndRemoval(_ package: SignedCLIPackage) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let archiveURL = root.appendingPathComponent("Build/release-verification/\(package.rawValue)/\(package.rawValue)-darwin-arm64.tar.gz")
    // Signing and the live SDK are optional on ordinary Swift-only CI.
    guard FileManager.default.fileExists(atPath: archiveURL.path) else { return }
    let archive = try Data(contentsOf: archiveURL)
    try fixture { _, store in
        #expect(throws: (any Error).self) { try store.publishBundle(package, archive: Data("wrong".utf8), replacing: nil) }
        _ = try store.publishBundle(package, archive: archive, replacing: nil)
        #expect(try store.bundleState(package).installed == package.catalog)
        #expect(throws: (any Error).self) { try store.publishBundle(package, archive: archive, replacing: nil) }
        let managed = try #require(ManagedPackage(rawValue: package.rawValue))
        let plan = try store.removalPlan([managed.packageName])
        _ = try store.uninstall(plan, connected: { true }, isRunning: { _ in false })
        #expect(try store.bundleState(package).installed == nil)
        _ = try store.publishBundle(package, archive: archive, replacing: nil)
        #expect(try store.bundleState(package).installed == package.catalog)
    }
}

@Test(arguments: [SignedCLIPackage.cf, .fly]) func signedCLIPublishesBothAliasesAndPreservesForeignCommands(_ package: SignedCLIPackage) throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("Build/release-verification/\(package.rawValue)/\(package.rawValue)-darwin-arm64.tar.gz")
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    let archive = try Data(contentsOf: url)
    try fixture { directory, store in
        let bin = directory.appendingPathComponent("managed/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let aliasName = try #require(package.alias)
        let alias = bin.appendingPathComponent(aliasName)
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: "other")
        #expect(throws: (any Error).self) { try store.publishBundle(package, archive: archive, replacing: nil) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == "other")
        try FileManager.default.removeItem(at: alias)
        _ = try store.publishBundle(package, archive: archive, replacing: nil)
        #expect(try store.bundleState(package).installed == package.catalog)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: alias.path) == package.rawValue)
        let managed = try #require(ManagedPackage(rawValue: package.rawValue))
        let plan = try store.removalPlan([managed.packageName])
        _ = try store.uninstall(plan, connected: { true }, isRunning: { _ in false })
        #expect(try store.publicLink("bin/" + aliasName) == nil)
        #expect(try store.bundleState(package).installed == nil)
    }
}

@Test func cloudflareIsotopeConflictsWithTheOrdinaryCfFormula() throws {
    try fixture { directory, store in
        let package = SignedCLIPackage.cf
        let digest = package.catalog.digest
        let generation = directory.appending(path: "managed/pkg/cf/\(digest)")
        try FileManager.default.createDirectory(at: generation, withIntermediateDirectories: true)
        let receipt = generation.appending(path: "receipt.json")
        try JSONEncoder().encode(package.catalog).write(to: receipt)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: receipt.path)
        try store.replacePublicLink("bin/cf", target: package.link(digest))
        try store.replacePublicLink("bin/cloudflare", target: "cf")
        #expect(try store.removalPlan(["cf"]).items.isEmpty)
        #expect(try store.removalPlan(["cloudflare-cli"]).items.map(\.name) == ["cloudflare-cli"])
        let error = #expect(throws: InstallError.self) {
            try store.preflightBottles(["cf"])
        }
        #expect(error?.localizedDescription == "cf conflicts with cloudflare-cli. Uninstall cloudflare-cli first.")
    }
}

@Test func retirementWaitsForPublicationAndKeepsItExcludedUntilRelease() throws {
    try fixture { _, store in
        let name = ".installer-lock"
        let active = openat(store.root, name, O_RDWR | O_CREAT | O_EXCL, 0o600)
        try #require(active >= 0)
        defer { close(active) }
        try #require(flock(active, LOCK_EX | LOCK_NB) == 0)
        var polls = 0
        try store.withRetirementLock(name, connected: {
            polls += 1
            if polls == 2 { #expect(flock(active, LOCK_UN) == 0) }
            return true
        }) {
            #expect(polls >= 2)
            #expect(throws: (any Error).self) { try store.locked {} }
        }
        try store.locked {}
    }
}

@Test func canceledRetirementLeavesActiveWorkAlone() throws {
    try fixture { _, store in
        try store.locked {
            var polls = 0
            #expect(throws: (any Error).self) {
                try store.withRetirementLock(".installer-lock", connected: {
                    polls += 1
                    return polls == 1
                }) { Issue.record("A canceled update began retirement") }
            }
        }
        try store.locked {}
    }
}

@Test func bundledCLIReplacementUsesTheComponentVersion() throws {
    try fixture { root, store in
        let installed = root.appendingPathComponent("managed/bin/bru")
        func publish(_ contents: String, name: String) throws {
            let source = root.appendingPathComponent(name)
            try Data(contents.utf8).write(to: source)
            try store.installCLI(source: source, verify: { _ in }, version: { url in
                let text = try String(contentsOf: url, encoding: .utf8)
                return Int(text.split(separator: " ", maxSplits: 1)[0])
            })
        }
        try publish("1 original", name: "first")
        try publish("1 rebuilt", name: "rebuilt")
        #expect(try String(contentsOf: installed, encoding: .utf8) == "1 original")
        try publish("2 update", name: "update")
        try publish("1 older", name: "older")
        #expect(try String(contentsOf: installed, encoding: .utf8) == "2 update")
    }
}
