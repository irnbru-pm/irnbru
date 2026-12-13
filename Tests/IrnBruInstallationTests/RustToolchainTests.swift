import Darwin
import Foundation
import Testing
@testable import IrnBruInstallation

private let stableToolchain = "rustup.stable"

private func rustManifest(_ version: String, link: String? = nil, contents: String? = nil, rustSource: Bool = false) throws -> Data {
    let bytes = Data((contents ?? version).utf8)
    var entries: [[String: Any]] = [["kind": "directory", "path": "bin"]]
    for command in ["cargo", "rustc", "rustdoc"] {
        entries.append(["kind": "file", "path": "bin/" + command, "size": bytes.count,
                        "digest": TreeManifest.hash(bytes), "executable": true])
    }
    if let link { entries.append(["kind": "symlink", "path": "bin/alias", "target": link]) }
    if rustSource {
        entries += [["kind": "directory", "path": "lib"], ["kind": "directory", "path": "lib/rustlib"],
                    ["kind": "file", "path": "lib/rustlib/manifest-rust-src", "size": 0,
                     "digest": TreeManifest.hash(Data()), "executable": false]]
    }

    let digest = TreeManifest.hash(try JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys]))
    let identity: [String: Any] = ["recipe": "rust-toolchain-v1", "name": stableToolchain, "version": version,
        "bottle_tag": "rustup", "bottle_url": "https://static.rust-lang.org/dist", "bottle_digest": digest,
        "metadata_digest": digest, "preparation_digest": digest, "dependencies": [], "keg_only": true]
    let encoded = try JSONSerialization.data(withJSONObject: identity, options: [.sortedKeys])
    return try JSONSerialization.data(withJSONObject: ["format": 1, "identity": String(decoding: encoded, as: UTF8.self),
                                                       "entries": entries], options: [.sortedKeys])
}

private func stagedRust(_ version: String, source: URL, updating: Bool = false, contents: String? = nil, rustSource: Bool = false) throws -> BottlePlan {
    let data = try rustManifest(version, contents: contents, rustSource: rustSource)
    let plan = try BottlePlan(requested: stableToolchain, manifests: [data], upgrading: updating)
    let bin = source.appendingPathComponent("pkg/\(stableToolchain)/\(plan.generations[0].manifest.generation)/bin")
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    for command in ["cargo", "rustc", "rustdoc"] {
        try Data((contents ?? version).utf8).write(to: bin.appendingPathComponent(command))
    }
    if rustSource {
        let rustlib = bin.deletingLastPathComponent().appendingPathComponent("lib/rustlib")
        try FileManager.default.createDirectory(at: rustlib, withIntermediateDirectories: true)
        try Data().write(to: rustlib.appendingPathComponent("manifest-rust-src"))
    }
    return plan
}

@Test func rustToolchainApprovalAndRemovalPublishOnlyTheReviewedGeneration() throws {
    let fs = FileManager.default
    let temp = try #require(realpath(fs.temporaryDirectory.path, nil))
    defer { free(temp) }
    let scratch = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: scratch) }
    let source = scratch.appendingPathComponent("source"), prefix = scratch.appendingPathComponent("prefix")
    let store = try InstallationStore(base: prefix, owner: getuid(), catalog: .current, verify: { _ in })
    let first = try stagedRust("1.99.0", source: source)
    let job = UUID(), connection = UUID()
    let review = try store.bottleReview(first, job: job)
    let selected = "opt/" + stableToolchain
    #expect(first.links.keys.sorted() == [selected])
    #expect(throws: (any Error).self) { try store.publishBottle(first, source: source, expectedState: review.state) { false } }
    #expect(try store.publicLink(selected) == nil)

    var permit = BottleApproval(review: review, connection: connection)
    try permit.consume(job: job.uuidString, digest: review.digest, connection: connection, connected: true)
    _ = try store.publishBottle(first, source: source, expectedState: review.state) { true }
    #expect(try store.publicLink(selected) == "../pkg/rustup.stable/1.99.0")
    let rustc = prefix.appendingPathComponent(selected + "/bin/rustc")
    #expect(try Data(contentsOf: rustc) == Data("1.99.0".utf8))
    let mode = try fs.attributesOfItem(atPath: rustc.resolvingSymlinksInPath().path)[.posixPermissions] as? NSNumber
    #expect(mode?.intValue == 0o555)
    #expect(try store.publicLink("bin/rustc") == nil)

    let rebuild = try stagedRust("1.99.0", source: source, updating: true, contents: "with new component", rustSource: true)
    let rebuildReview = try store.bottleReview(rebuild, job: UUID())
    #expect(rebuildReview.rustChanges?.added == ["rust-src"])
    #expect(rebuildReview.rustChanges?.removed == [])
    _ = try store.publishBottle(rebuild, source: source, expectedState: rebuildReview.state) { true }
    #expect(try store.publicLink(selected) == "../pkg/rustup.stable/1.99.0_2")
    let retained = prefix.appendingPathComponent("pkg/rustup.stable/1.99.0/bin/rustc")
    #expect(try Data(contentsOf: retained) == Data("1.99.0".utf8))
    #expect(try Data(contentsOf: rustc) == Data("with new component".utf8))
    #expect(try store.bottleReview(rebuild, job: UUID()).current)

    let update = try stagedRust("1.99.1", source: source, updating: true)
    let newer = try stagedRust("1.100.0", source: source, updating: true)
    let updateJob = UUID()
    let updateReview = try store.bottleReview(update, job: updateJob)
    let newerReview = try store.bottleReview(newer, job: updateJob)
    var updatePermit = BottleApproval(review: updateReview, connection: connection)
    #expect(throws: (any Error).self) {
        try updatePermit.consume(job: updateJob.uuidString, digest: newerReview.digest, connection: connection, connected: true)
    }
    _ = try store.publishBottle(newer, source: source, expectedState: newerReview.state) { true }
    #expect(throws: (any Error).self) { try store.publishBottle(update, source: source, expectedState: updateReview.state) { true } }
    #expect(try Data(contentsOf: rustc) == Data("1.100.0".utf8))

    let removal = try store.removalPlan([stableToolchain])
    #expect(throws: (any Error).self) { try store.uninstall(removal, connected: { false }, isRunning: { _ in false }) }
    #expect(fs.fileExists(atPath: rustc.path))
    let removalJob = UUID(), removalReview = try removal.review(job: removalJob)
    var removalPermit = BottleApproval(review: removalReview, connection: connection)
    try removalPermit.consume(job: removalJob.uuidString, digest: removalReview.digest, connection: connection, connected: true)
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    #expect(try store.publicLink(selected) == nil)
}

@Test(arguments: ["/opt/bru/etc/rustup", "../../../../etc/rustup", "/etc/passwd"])
func rustToolchainRejectsLinksOutsideItsSysroot(_ target: String) throws {
    #expect(throws: (any Error).self) { try PreparedGeneration.decode(rustManifest("1.100.0", link: target)) }
    _ = try PreparedGeneration.decode(rustManifest("1.100.0", link: "rustc"))
}

@Test func rustupPreflightPreservesAnExistingCargoCommand() throws {
    let fs = FileManager.default
    let temp = try #require(realpath(fs.temporaryDirectory.path, nil))
    defer { free(temp) }
    let scratch = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    defer { try? fs.removeItem(at: scratch) }
    let store = try InstallationStore(base: scratch, owner: getuid(), catalog: .current, verify: { _ in })
    try store.preflightBottles(["rustup"])
    try store.replacePublicLink("bin/cargo", target: "../opt/rust/bin/cargo")
    #expect(throws: (any Error).self) { try store.preflightBottles(["rustup"]) }
    #expect(try store.publicLink("bin/cargo") == "../opt/rust/bin/cargo")
}
