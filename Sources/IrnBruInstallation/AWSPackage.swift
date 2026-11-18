import Foundation

extension AWSCatalog {
    public static func validatePackage(_ data: Data) throws {
        guard !data.isEmpty, data.count <= 128 * 1024 * 1024, TreeManifest.hash(data) == packageDigest else {
            throw InstallError.message("AWS package does not match this app's reviewed catalog.")
        }
    }
}
