import Foundation
import IrnBruCore

// Each preparation job keeps its own verified snapshot, even if the helper
// refreshes the catalog while the review window is open.
struct VendorCatalog: Sendable {
    struct Release: Decodable, Sendable {
        let version, archive: String
        let files: [String: String]

        func validate(paths: Set<String>) throws {
            guard StableVersion(version) != nil, Catalog.validDigest(archive),
                  Set(files.keys) == paths, files.values.allSatisfy(Catalog.validDigest)
            else { throw ReviewedCatalog.Failure.format }
        }
    }
    let mise, uv: Release

    init(cms: Data) throws {
        struct Envelope: Decodable {
            struct Vendors: Decodable {
                let mise, uv: Release
            }
            let vendors: Vendors
        }
        let payload = try ReviewedCatalog(cms).payload
        let vendors = try JSONDecoder().decode(Envelope.self, from: payload).vendors
        mise = vendors.mise
        uv = vendors.uv
        try mise.validate(paths: MiseRelease.paths)
        try uv.validate(paths: UVRelease.paths)
    }

    // Only incoming worker receipts need the current pins. Sealed receipts
    // retain their own file digests across subsequent catalog revisions.
    func validate(_ manifest: PreparedGeneration) throws {
        let id = try manifest.descriptor()
        let release: Release
        switch id.name {
        case "mise": release = mise
        case "uv": release = uv
        default: return
        }
        guard id.version == release.version, id.bottle_digest == release.archive,
              manifest.entries.allSatisfy({ $0.kind == "directory" || release.files[$0.path] == $0.digest })
        else { throw BottlePlan.invalid() }
    }
}
