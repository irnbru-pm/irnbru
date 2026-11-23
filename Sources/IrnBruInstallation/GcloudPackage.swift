import Foundation
import Security

// The signed app build supplies a pin for the exact locally signed artifact.
private protocol UnpreparedGcloud {}
enum GcloudBuild: UnpreparedGcloud {}
extension UnpreparedGcloud {
    static var catalog: Catalog { Catalog(digest: "", version: "unprepared", size: 0) }
    static var codeHash: String { "" }
}

public enum GcloudPackage {
    public static let catalog = GcloudBuild.catalog
    public static let codeHash = GcloudBuild.codeHash
    public static let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gcloud\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    static let suffix = "Gcloud.app/Contents/MacOS/gcloud"
    static func link(_ digest: String) -> String { "../pkg/gcloud/\(digest)/\(suffix)" }
    public static var executable: String { "/opt/bru/pkg/gcloud/\(catalog.digest)/\(suffix)" }
    public static func isActive() throws -> Bool {
        try FileManager.default.destinationOfSymbolicLink(atPath: "/opt/bru/bin/gcloud") == link(catalog.digest)
    }

    static func verify(_ bundle: URL) throws {
        var code: SecStaticCode?, rule: SecRequirement?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), rule) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let hash = values[kSecCodeInfoUnique as String] as? Data,
              hash.map({ String(format: "%02x", $0) }).joined() == codeHash else {
            throw InstallError.message("The signed gcloud bundle differs from the reviewed build.")
        }
    }
}

extension InstallationStore {
    func activeGcloud() throws -> Catalog? {
        guard let target = try publicLink("bin/gcloud") else { return nil }
        let parts = target.split(separator: "/")
        guard parts.count == 8 else { throw InstallError.message("Unrecognized gcloud link.") }
        let digest = String(parts[3])
        guard Catalog.validDigest(digest), target == GcloudPackage.link(digest) else { throw InstallError.message("Unmanaged gcloud link.") }
        return try gcloudReceipt(digest)
    }

    func gcloudReceipt(_ digest: String) throws -> Catalog {
        guard Catalog.validDigest(digest) else { throw InstallError.message("Invalid gcloud generation.") }
        let fd = try treeParent(["pkg", "gcloud", digest, "receipt.json"], root: root, create: false, protected: true)
        defer { close(fd) }
        let data = try treeRead("receipt.json", parent: fd, size: nil, mode: 0o444, limit: 8192)
        let receipt = try JSONDecoder().decode(Catalog.self, from: data)
        guard receipt.digest == digest else { throw InstallError.message("Invalid gcloud receipt.") }
        return receipt
    }

    public func gcloudState() throws -> InstallationState {
        try locked { InstallationState(installed: try activeGcloud(), candidate: GcloudPackage.catalog) }
    }

    public func publishGcloud(archive: Data, replacing: String?) throws -> String {
        let candidate = GcloudPackage.catalog
        try candidate.validate(archive, requestedDigest: candidate.digest)
        return try locked {
            let active = try activeGcloud()
            guard active?.digest == replacing else { throw InstallError.message("Google Cloud CLI installation changed. Refresh and retry.") }
            let rack = try packageDirectory("gcloud")
            defer { close(rack) }
            let parent = base.appendingPathComponent("pkg/gcloud")
            let final = parent.appendingPathComponent(candidate.digest)
            if !FileManager.default.fileExists(atPath: final.path) {
                let stage = parent.appendingPathComponent(".stage-" + UUID().uuidString)
                try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                defer { try? FileManager.default.removeItem(at: stage) }
                let input = stage.appendingPathComponent("artifact.tgz")
                try archive.write(to: input)
                let tar = Process()
                tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
                tar.arguments = ["-xpf", input.path, "--no-same-owner", "--no-acls", "--no-xattrs", "--no-mac-metadata", "-C", stage.path]
                tar.environment = ["PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"]
                try tar.run(); tar.waitUntilExit()
                guard tar.terminationStatus == 0 else { throw InstallError.message("Could not unpack the pinned gcloud archive.") }
                try FileManager.default.removeItem(at: input)
                try GcloudPackage.verify(stage.appendingPathComponent("Gcloud.app"))
                let fd = open(stage.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                guard fd >= 0 else { throw Self.failure() }
                defer { close(fd) }
                try treeWrite("receipt.json", parent: fd, bytes: JSONEncoder().encode(candidate), mode: 0o444)
                guard fchmod(fd, 0o755) == 0, fsync(fd) == 0,
                      rename(stage.path, final.path) == 0, fsync(rack) == 0 else { throw Self.failure() }
            } else {
                try GcloudPackage.verify(final.appendingPathComponent("Gcloud.app"))
                guard try gcloudReceipt(candidate.digest) == candidate else { throw InstallError.message("Invalid gcloud generation receipt.") }
            }
            try replacePublicLink("bin/gcloud", target: GcloudPackage.link(candidate.digest))
            return "Installed Google Cloud CLI \(candidate.version) at /opt/bru/bin/gcloud."
        }
    }
}
