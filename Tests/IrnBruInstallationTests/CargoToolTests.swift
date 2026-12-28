import Foundation
import Testing
@testable import IrnBruInstallation

@Test(arguments: [false, true])
func approvedCargoToolPublicationAndRemoval(binstall: Bool) throws {
    func request(_ binary: Bool, fallback: Bool = false, signed: Bool = false) throws -> PreparedPackage {
        let wire = #"cargo:{"channel":"stable","name":"example","version":"1.2.3","locked":false,"signed":\#(signed),"fallback":\#(fallback),"binstall":\#(binary)}"#
        return try #require(try PreparedPackage(wire: wire))
    }
    let requestForMode = try request(binstall)
    let name = requestForMode.storeName
    let bytes = Data("compiled tool".utf8)
    let digest = TreeManifest.hash(bytes)
    let identity = try JSONEncoder().encode(PreparedGeneration.Identity(
        recipe: "cargo-tool-v1", name: name, version: "1.2.3", bottle_url: "https://crates.io/crates/example",
        bottle_digest: digest, bottle_tag: binstall ? "binstall" : "cargo", metadata_digest: digest, dependencies: [],
        preparation_digest: digest, preparation_notices: nil, keg_only: false))
    let commands = ["example", "companion"]
    let receipt = PreparedGeneration(format: 1, identity: String(decoding: identity, as: UTF8.self), entries: [
        .init(path: "bin", kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
    ] + commands.map {
        .init(path: "bin/" + $0, kind: "file", digest: digest, size: bytes.count, executable: true, target: nil)
    })
    let plan = try BottlePlan(requested: name, manifests: [JSONEncoder().encode(receipt)])
    try requestForMode.validate(plan)
    let automatic = try request(true, fallback: true)
    try automatic.validate(plan)
    #expect(throws: (any Error).self) { try request(true, fallback: true, signed: true) }
    #expect(throws: (any Error).self) { try request(false, fallback: true) }
    let wrongMode = try request(!binstall)
    #expect(throws: (any Error).self) { try wrongMode.validate(plan) }

    let fs = FileManager.default
    let temp = try #require(realpath(fs.temporaryDirectory.path, nil))
    defer { free(temp) }
    let scratch = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: scratch) }
    let base = scratch.appendingPathComponent("store")
    let source = scratch.appendingPathComponent("source")
    let staged = source.appendingPathComponent("pkg/\(name)/\(receipt.generation)/bin")
    try fs.createDirectory(at: staged, withIntermediateDirectories: true)
    for command in commands { try bytes.write(to: staged.appendingPathComponent(command)) }
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let review = try store.bottleReview(plan, job: UUID())
    #expect(review.cargoCrateName == "example")
    #expect(commands.allSatisfy { review.destinations.contains("/opt/bru/bin/" + $0) })
    #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { false } }
    #expect(try store.publicLink("bin/example") == nil)
    #expect(try store.publishBottle(plan, source: source, expectedState: review.state) { true } == "Installed example@1.2.3.")
    for command in commands { #expect(try Data(contentsOf: base.appendingPathComponent("bin/" + command)) == bytes) }
    #expect(try store.installedBottles().packages.first?["source"] == "cargo")
    let removal = try store.removalPlan([name])
    #expect(try removal.review(job: UUID()).cargoCrateName == "example")
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    for command in commands { #expect(try store.publicLink("bin/" + command) == nil) }
}
