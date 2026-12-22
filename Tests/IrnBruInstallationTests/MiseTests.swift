import Foundation
import Testing
@testable import IrnBruInstallation

@Test func miseReviewPinsSourceAndDisclosesToolInstalls() throws {
    func resolve(url: String = MiseRelease.url, notices: [String] = [MiseRelease.notice]) throws -> ResolvedBottlePlan {
        let package = ResolvedBottlePlan.Package(name: "mise", version: MiseRelease.version,
            bottle_url: url, bottle_digest: MiseRelease.archive, bottle_tag: MiseRelease.tag,
            metadata_digest: MiseRelease.archive, dependencies: [], notices: notices,
            cask_binaries: nil, keg_only: false)
        return try ResolvedBottlePlan(data: JSONEncoder().encode([package]))
    }
    #expect(try resolve().packageNames == ["mise"])
    #expect(throws: (any Error).self) { try resolve(url: "https://example.org/mise") }
    #expect(throws: (any Error).self) { try resolve(notices: []) }
}

@Test func misePublishesOnlyReviewedFiles() throws {
    let id = PreparedGeneration.Identity(recipe: "full-bottle-v7", name: "mise", version: MiseRelease.version,
        bottle_url: MiseRelease.url, bottle_digest: MiseRelease.archive, bottle_tag: MiseRelease.tag,
        metadata_digest: MiseRelease.archive, dependencies: [], preparation_digest: MiseRelease.archive,
        preparation_notices: [MiseRelease.notice], keg_only: false)
    func plan(_ files: [String: String]) throws -> BottlePlan {
        var entries = MiseRelease.directories.map {
            PreparedGeneration.Entry(path: $0, kind: "directory", digest: nil, size: nil, executable: nil, target: nil)
        }
        for (path, digest) in files {
            entries.append(.init(path: path, kind: "file", digest: digest, size: 10, executable: path == "bin/mise", target: nil))
        }
        let manifest = PreparedGeneration(format: 1, identity: String(decoding: try JSONEncoder().encode(id), as: UTF8.self), entries: entries)
        return try BottlePlan(requested: "mise", manifests: [JSONEncoder().encode(manifest)])
    }
    let links = try plan(MiseRelease.files).links
    #expect(links["bin/mise"] == "../pkg/mise/\(MiseRelease.version)/bin/mise")
    #expect(links["share/man/man1/mise.1"] != nil)
    for path in ["bin/mise", "lib/mise/mise-self-update-instructions.toml", "share/fish/vendor_conf.d/mise-activate.fish"] {
        var tampered = MiseRelease.files
        tampered[path] = MiseRelease.archive
        #expect(throws: (any Error).self) { try plan(tampered) }
    }
}
