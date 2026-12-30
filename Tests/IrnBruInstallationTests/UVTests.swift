import Foundation
import Testing
@testable import IrnBruInstallation

@Test(arguments: ["3.13", "3.13.1t", "3.013.0", "3.13.256", "../3.13.1", "3.13.1\n", "3.13.1/evil"])
func uvRejectsNonExactWorkerRequests(_ version: String) {
    #expect(throws: (any Error).self) { try PreparedPackage(wire: "uv:" + version) }
}

@Test func uvVendorPinsAndLauncherPublication() throws {
    let vendors = try VendorCatalog(cms: signedVendorFixture())
    let pin = vendors.uv
    let id = PreparedGeneration.Identity(recipe: "full-bottle-v7", name: "uv", version: pin.version,
        bottle_url: UVRelease.url(pin.version), bottle_digest: pin.archive, bottle_tag: UVRelease.tag,
        metadata_digest: pin.archive, dependencies: [], preparation_digest: pin.archive,
        preparation_notices: nil, keg_only: false)
    func plan(_ pins: [String: String]) throws -> BottlePlan {
        var entries = [PreparedGeneration.Entry(path: "bin", kind: "directory", digest: nil, size: nil, executable: nil, target: nil)]
        for (path, digest) in pins {
            entries.append(.init(path: path, kind: "file", digest: digest, size: 10, executable: true, target: nil))
        }
        let manifest = PreparedGeneration(format: 1, identity: String(decoding: try JSONEncoder().encode(id), as: UTF8.self), entries: entries)
        try vendors.validate(manifest)
        return try BottlePlan(requested: "uv", manifests: [JSONEncoder().encode(manifest)])
    }
    let links = try plan(pin.files).links
    #expect(links == ["bin/uv": "bru", "bin/uvx": "bru", "opt/uv": "../pkg/uv/" + pin.version])
    var tampered = pin.files
    tampered["bin/uv"] = pin.archive
    #expect(throws: (any Error).self) { try plan(tampered) }
    tampered.removeValue(forKey: "bin/uv")
    #expect(throws: (any Error).self) { try plan(tampered) }
}

@Test func uvProtectedPythonLifecycle() throws {
    let fs = FileManager.default
    let temp = try #require(realpath(fs.temporaryDirectory.path, nil))
    defer { free(temp) }
    let scratch = URL(fileURLWithPath: String(cString: temp)).appendingPathComponent(UUID().uuidString)
    try fs.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fs.removeItem(at: scratch) }
    let base = scratch.appendingPathComponent("store")
    let store = try InstallationStore(base: base, owner: getuid(), catalog: .current, verify: { _ in })
    let fixtures = ProcessInfo.processInfo.environment["BRU_UV_TEST_ROOT"]
    for version in ["3.12.16", "3.13.18"] {
        let request = try #require(try PreparedPackage(wire: "uv:" + version))
        let name = request.storeName
        let binary = "python" + version.split(separator: ".").prefix(2).joined(separator: ".")
        let source = fixtures.map { URL(fileURLWithPath: $0).appendingPathComponent(version + "/output") } ?? scratch.appendingPathComponent(version)
        let rack = source.appendingPathComponent("pkg/" + name)
        let data: Data
        if fixtures != nil {
            data = try Data(contentsOf: rack.appendingPathComponent(version + ".json"))
        } else {
            let bin = rack.appendingPathComponent(version + "/bin")
            try fs.createDirectory(at: bin, withIntermediateDirectories: true)
            let bytes = Data(version.utf8)
            try bytes.write(to: bin.appendingPathComponent(binary))
            try fs.createSymbolicLink(atPath: bin.appendingPathComponent("python3").path, withDestinationPath: binary)
            let digest = TreeManifest.hash(bytes)
            let id = PreparedGeneration.Identity(recipe: "uv-python-v1", name: name, version: version,
                bottle_url: "https://github.com/astral-sh/python-build-standalone/releases/tag/20261215",
                bottle_digest: digest, bottle_tag: "uv", metadata_digest: digest, dependencies: [],
                preparation_digest: digest, preparation_notices: nil, keg_only: true)
            let receipt = PreparedGeneration(format: 1, identity: String(decoding: try JSONEncoder().encode(id), as: UTF8.self), entries: [
                .init(path: "bin", kind: "directory", digest: nil, size: nil, executable: nil, target: nil),
                .init(path: "bin/" + binary, kind: "file", digest: digest, size: bytes.count, executable: true, target: nil),
                .init(path: "bin/python3", kind: "symlink", digest: nil, size: nil, executable: nil, target: binary)
            ])
            data = try JSONEncoder().encode(receipt)
        }
        let plan = try BottlePlan(requested: name, manifests: [data])
        try request.validate(plan)
        let other = try #require(try PreparedPackage(wire: "uv:3.13.0"))
        #expect(throws: (any Error).self) { try other.validate(plan) }
        #expect(plan.links == ["opt/" + name: "../pkg/" + name + "/" + version])
        let review = try store.bottleReview(plan, job: UUID())
        #expect(throws: (any Error).self) { try store.publishBottle(plan, source: source, expectedState: review.state) { false } }
        #expect(try store.publicLink("opt/" + name) == nil)
        _ = try store.publishBottle(plan, source: source, expectedState: review.state) { true }
        let path = base.appendingPathComponent("opt/" + name + "/bin/" + binary).path
        #expect(fs.isExecutableFile(atPath: path))
        #expect(!fs.isWritableFile(atPath: path))
        let again = try BottlePlan(requested: name, manifests: [data], upgrading: true)
        #expect(try store.bottleReview(again, job: UUID()).current)
    }
    #expect(try store.installedBottles().packages.map { $0["source"] } == ["uv", "uv"])
    let removal = try store.removalPlan(["uv-python@3.12.16"])
    _ = try store.uninstall(removal, connected: { true }, isRunning: { _ in false })
    #expect(try store.publicLink("opt/uv-python@3.12.16") == nil)
    #expect(try store.publicLink("opt/uv-python@3.13.18") != nil)
}
