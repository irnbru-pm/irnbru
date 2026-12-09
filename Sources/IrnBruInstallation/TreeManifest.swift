import Foundation
import CryptoKit

public struct TreeManifest: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let path: String
        public let digest: String
        public let size: Int
        public let executable: Bool
        public let native: Bool
    }
    public let format: Int
    public let version: String
    public let files: [File]

    public static func decode(_ data: Data, digest: String, entryPoint: String = "aws") throws -> Self {
        guard data.count <= 4 * 1024 * 1024, Catalog.validDigest(digest), hash(data) == digest else {
            throw InstallError.message("The distribution manifest does not match the reviewed catalog.")
        }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        guard manifest.format == 1, StableVersion(manifest.version) != nil,
              !manifest.files.isEmpty, manifest.files.count <= 12000 else { throw InstallError.message("Invalid distribution manifest.") }
        var names: Set<String> = [], total = 0
        for file in manifest.files {
            let parts = file.path.split(separator: "/", omittingEmptySubsequences: false)
            guard file.path.utf8.count <= 1024, !parts.isEmpty,
                  parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }),
                  file.path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }), file.path != "receipt.json",
                  names.insert(file.path).inserted, Catalog.validDigest(file.digest),
                  file.size >= 0, file.size <= 128 * 1024 * 1024 else { throw InstallError.message("Unsafe distribution entry.") }
            total += file.size
            guard total <= 512 * 1024 * 1024 else { throw InstallError.message("Distribution exceeds size limits.") }
        }
        for file in manifest.files {
            var parent = (file.path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                guard !names.contains(parent) else { throw InstallError.message("Distribution path conflicts with a file.") }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        guard manifest.files.contains(where: { $0.path == entryPoint && $0.native && $0.executable }) else { throw InstallError.message("Missing native distribution entry point.") }
        return manifest
    }
    public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

extension AWSCatalog {
    static var candidate: Catalog {
        Catalog(digest: artifactDigest, version: version, size: 0, componentVersion: launcherVersion)
    }
    public static var artifactDigest: String {
        combinedDigest(manifest: manifestDigest, launcher: launcherDigest, launcherVersion: launcherVersion)
    }
    public static func combinedDigest(manifest: String, launcher: String, launcherVersion: Int? = nil) -> String {
        let version = launcherVersion.map { "\n\($0)" } ?? ""
        return TreeManifest.hash(Data((manifest + "\n" + launcher + version).utf8))
    }
}
