import Foundation
import Testing
@testable import IrnBruInstallation

@Test(arguments: ["./cmd/tool", "./cmd/tool@latest", "example.com/...@latest", "example.com/tool@"])
func protectedGoRejectsLocalPathsAndPatterns(_ spec: String) {
    #expect(throws: (any Error).self) { try GoTool(spec) }
}

@Test func approvedGoToolPublicationAndRemoval() throws {
    let packagePath = "example.com/Tool/cmd/demo"
    let request = try #require(try PreparedPackage(wire: "go:" + packagePath + "@latest"))
    let name = request.storeName
    let bytes = Data("compiled tool".utf8)
    let digest = TreeManifest.hash(bytes)
    let identity = try JSONEncoder().encode(PreparedGeneration.Identity(
        recipe: "go-tool-v1", name: name, version: "v1.2.3", bottle_url: "https://pkg.go.dev/" + packagePath,
        bottle_digest: digest, bottle_tag: "go", metadata_digest: digest, dependencies: [],
        preparation_digest: digest, preparation_notices: nil, keg_only: false))
    let receipt = PreparedGeneration(format: 1, identity: String(decoding: identity, as: UTF8.self), entries: [
        .init(path: "bin", kind: "directory", digest: nil, size: nil, executable: nil, target: nil),
        .init(path: "bin/demo", kind: "file", digest: digest, size: bytes.count, executable: true, target: nil)
    ])
    let plan = try BottlePlan(requested: name, manifests: [JSONEncoder().encode(receipt)])
    try request.validate(plan)
    let otherRequest = try #require(try PreparedPackage(wire: "go:example.com/Other/cmd/demo@latest"))
    #expect(throws: (any Error).self) { try otherRequest.validate(plan) }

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
    try bytes.write(to: staged.appendingPathComponent("demo"))
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let review = try store.bottleReview(plan, job: UUID())
    #expect(review.goPackagePath == packagePath)
    #expect(review.destinations.contains("/opt/bru/bin/demo"))
    #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { false } }
    #expect(try store.publicLink("bin/demo") == nil)

    let result = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
    #expect(result == "Installed \(packagePath)@v1.2.3.")
    #expect(try Data(contentsOf: base.appendingPathComponent("bin/demo")) == bytes)
    let inventory = try store.installedBottles().packages
    #expect(inventory.first?["source"] == "go")
    #expect(inventory.first?["goPackagePath"] == packagePath)
    #expect(inventory.first?["version"] == "v1.2.3")

    let removal = try store.removalPlan([name])
    #expect(try removal.review(job: UUID()).goPackagePath == packagePath)
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    #expect(try store.publicLink("bin/demo") == nil)
}

@Test func bruGoCommandUsesLauncherOnlyForTheCompilerPackage() {
    #expect(BottlePlan.publishedTarget("../pkg/go/1.27.4/bin/go") == "bru")
    #expect(BottlePlan.publishedTarget("../pkg/go/1.27.4/bin/gofmt") == "../pkg/go/1.27.4/bin/gofmt")
}
