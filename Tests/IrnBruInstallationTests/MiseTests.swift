import Foundation
import Testing
@testable import IrnBruInstallation

@Test func miseReviewPinsSourceAndDisclosesToolInstalls() throws {
    let vendors = try VendorCatalog(cms: signedVendorFixture())
    let pin = vendors.mise
    func resolve(url: String = MiseRelease.url(pin.version), notices: [String] = [MiseRelease.notice]) throws -> ResolvedBottlePlan {
        let package = ResolvedBottlePlan.Package(name: "mise", version: pin.version,
            bottle_url: url, bottle_digest: pin.archive, bottle_tag: MiseRelease.tag,
            metadata_digest: pin.archive, dependencies: [], notices: notices,
            cask_binaries: nil, keg_only: false)
        return try ResolvedBottlePlan(data: JSONEncoder().encode([package]), vendors: vendors)
    }
    #expect(try resolve().packageNames == ["mise"])
    #expect(throws: (any Error).self) { try resolve(url: "https://example.org/mise") }
    #expect(throws: (any Error).self) { try resolve(notices: []) }
}

@Test func misePublishesOnlyReviewedFiles() throws {
    let vendors = try VendorCatalog(cms: signedVendorFixture())
    let pin = vendors.mise
    let id = PreparedGeneration.Identity(recipe: "full-bottle-v7", name: "mise", version: pin.version,
        bottle_url: MiseRelease.url(pin.version), bottle_digest: pin.archive, bottle_tag: MiseRelease.tag,
        metadata_digest: pin.archive, dependencies: [], preparation_digest: pin.archive,
        preparation_notices: [MiseRelease.notice], keg_only: false)
    func plan(_ files: [String: String]) throws -> BottlePlan {
        var entries = MiseRelease.directories.map {
            PreparedGeneration.Entry(path: $0, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
        }
        for (path, digest) in files {
            entries.append(.init(path: path, kind: "file", digest: digest, size: 10, executable: path == "bin/mise", target: nil))
        }
        let manifest = PreparedGeneration(format: 1, identity: String(decoding: try JSONEncoder().encode(id), as: UTF8.self), entries: entries)
        try vendors.validate(manifest)
        return try BottlePlan(requested: "mise", manifests: [JSONEncoder().encode(manifest)])
    }
    let links = try plan(pin.files).links
    #expect(links["bin/mise"] == "../pkg/mise/\(pin.version)/bin/mise")
    #expect(links["share/man/man1/mise.1"] != nil)
    for path in ["bin/mise", "lib/mise/mise-self-update-instructions.toml", "share/fish/vendor_conf.d/mise-activate.fish"] {
        var tampered = pin.files
        tampered[path] = pin.archive
        #expect(throws: (any Error).self) { try plan(tampered) }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["BRU_VENDOR_TEST_ROOT"] != nil))
func stagedVendorReleasesMatchInstallerPins() throws {
    let root = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["BRU_VENDOR_TEST_ROOT"]))
    let vendors = try VendorCatalog(cms: signedVendorFixture())
    for (name, pin) in [("mise", vendors.mise), ("uv", vendors.uv)] {
        let base = root.appendingPathComponent("pkg/\(name)/\(pin.version)")
        let data = try Data(contentsOf: base.appendingPathExtension("json"))
        let manifest = try PreparedGeneration.decode(data)
        try vendors.validate(manifest)
        _ = try BottlePlan(requested: name, manifests: [data])
        for (path, digest) in pin.files {
            #expect(try TreeManifest.hash(Data(contentsOf: base.appendingPathComponent(path))) == digest)
        }
    }
}
