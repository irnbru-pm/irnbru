import Foundation
import IrnBruCore

public struct AWSCatalog: Sendable {
    public let version, packageDigest, manifestDigest: String
    public let cms: Data
    let manifest: Data

    public init(cms: Data) throws {
        struct Envelope: Decodable {
            struct Vendors: Decodable {
                struct Pin: Decodable { let version, packageDigest, manifestDigest: String }
                let aws: Pin
            }
            let vendors: Vendors
        }
        let catalog = try ReviewedCatalog(cms)
        let envelope = try JSONDecoder().decode(Envelope.self, from: catalog.payload)
        let pin = envelope.vendors.aws
        self.cms = cms
        version = pin.version
        packageDigest = pin.packageDigest
        manifestDigest = pin.manifestDigest
        manifest = try catalog.awsManifest()
        guard StableVersion(version) != nil, Catalog.validDigest(packageDigest),
              TreeManifest.hash(manifest) == manifestDigest else { throw ReviewedCatalog.Failure.format }
    }

    public func validatePackage(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 128 * 1024 * 1024, TreeManifest.hash(data) == packageDigest else {
            throw InstallError.message("AWS package does not match the signed catalog.")
        }
    }
}
