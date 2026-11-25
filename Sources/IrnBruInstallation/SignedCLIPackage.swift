import Foundation
import Security

// The signed app build supplies a pin for the exact locally signed artifact.
private protocol UnpreparedGcloud {}
enum GcloudBuild: UnpreparedGcloud {}
extension UnpreparedGcloud {
    static var catalog: Catalog { Catalog(digest: "", version: "unprepared", size: 0) }
    static var codeHash: String { "" }
}

enum AzBuild: UnpreparedGcloud {}
enum VercelBuild: UnpreparedGcloud {}
enum FirebaseBuild: UnpreparedGcloud {}
enum SupabaseBuild: UnpreparedGcloud {}
enum RailwayBuild: UnpreparedGcloud {}
enum DoctlBuild: UnpreparedGcloud {}
enum FlyBuild: UnpreparedGcloud {}

public enum SignedCLIPackage: String, CaseIterable, Sendable {
    case gcloud, cf, fly, az, doctl, vercel, firebase, supabase, railway
    public var catalog: Catalog {
        switch self {
        case .az: AzBuild.catalog
        case .doctl: DoctlBuild.catalog
        case .fly: FlyBuild.catalog
        case .gcloud: GcloudBuild.catalog
        case .vercel: VercelBuild.catalog
        case .firebase: FirebaseBuild.catalog
        case .supabase: SupabaseBuild.catalog
        case .railway: RailwayBuild.catalog
        case .cf: Catalog(digest: "e8b1d470f269cafa2dd893c4c8332996485616c823891dd938ed3be3964f6901", version: "1.0.0-rc.4-irnbru.1", size: 40303447)
        }
    }
    public var codeHash: String {
        switch self {
        case .az: AzBuild.codeHash
        case .doctl: DoctlBuild.codeHash
        case .fly: FlyBuild.codeHash
        case .gcloud: GcloudBuild.codeHash
        case .vercel: VercelBuild.codeHash
        case .firebase: FirebaseBuild.codeHash
        case .supabase: SupabaseBuild.codeHash
        case .railway: RailwayBuild.codeHash
        case .cf: "f0bb7ae308ea0f13f31f7bb386a53a628f8ee476"
        }
    }
    public var requirement: String { "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.\(rawValue)\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists" }
    var alias: String? { self == .fly ? "flyctl" : self == .cf ? "cloudflare" : self == .vercel ? "vc" : nil }
    var bundleName: String { rawValue.capitalized + ".app" }
    func link(_ digest: String) -> String { "../pkg/\(rawValue)/\(digest)/\(bundleName)/Contents/MacOS/\(rawValue)" }
    public var executable: String { "/opt/bru/pkg/\(rawValue)/\(catalog.digest)/\(bundleName)/Contents/MacOS/\(rawValue)" }
    public func isActive() throws -> Bool {
        try FileManager.default.destinationOfSymbolicLink(atPath: "/opt/bru/bin/\(rawValue)") == link(catalog.digest)
    }

    func verify(_ bundle: URL) throws {
        var code: SecStaticCode?, rule: SecRequirement?, info: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(requirement as CFString, [], &rule) == errSecSuccess, let rule,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), rule) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let hash = values[kSecCodeInfoUnique as String] as? Data,
              hash.map({ String(format: "%02x", $0) }).joined() == codeHash else {
            throw InstallError.message("The signed \(rawValue) bundle differs from the reviewed build.")
        }
    }
}

extension InstallationStore {
    func activeBundle(_ package: SignedCLIPackage) throws -> Catalog? {
        guard let target = try publicLink("bin/" + package.rawValue) else { return nil }
        let parts = target.split(separator: "/")
        guard parts.count == 8 else { throw InstallError.message("Unrecognized \(package.rawValue) link.") }
        let digest = String(parts[3])
        guard Catalog.validDigest(digest), target == package.link(digest) else { throw InstallError.message("Unmanaged \(package.rawValue) link.") }
        return try bundleReceipt(package, digest)
    }

    func bundleReceipt(_ package: SignedCLIPackage, _ digest: String) throws -> Catalog {
        guard Catalog.validDigest(digest) else { throw InstallError.message("Invalid \(package.rawValue) generation.") }
        let fd = try treeParent(["pkg", package.rawValue, digest, "receipt.json"], root: root, create: false, protected: true)
        defer { close(fd) }
        let data = try treeRead("receipt.json", parent: fd, size: nil, mode: 0o444, limit: 8192)
        let receipt = try JSONDecoder().decode(Catalog.self, from: data)
        guard receipt.digest == digest else { throw InstallError.message("Invalid \(package.rawValue) receipt.") }
        return receipt
    }

    public func bundleState(_ package: SignedCLIPackage) throws -> InstallationState {
        try locked { InstallationState(installed: try activeBundle(package), candidate: package.catalog) }
    }

    public func publishBundle(_ package: SignedCLIPackage, archive: Data, replacing: String?) throws -> String {
        let candidate = package.catalog
        try candidate.validate(archive, requestedDigest: candidate.digest)
        return try locked {
            let active = try activeBundle(package)
            guard active?.digest == replacing else { throw InstallError.message("The \(package.rawValue) installation changed. Refresh and retry.") }
            if let alias = package.alias, let existing = try publicLink("bin/" + alias), existing != package.rawValue { throw InstallError.message("The \(alias) command is already owned by another installation.") }
            let rack = try packageDirectory(package.rawValue)
            defer { close(rack) }
            let parent = base.appendingPathComponent("pkg/" + package.rawValue)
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
                guard tar.terminationStatus == 0 else { throw InstallError.message("Could not unpack the pinned \(package.rawValue) archive.") }
                try FileManager.default.removeItem(at: input)
                try package.verify(stage.appendingPathComponent(package.bundleName))
                let fd = open(stage.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                guard fd >= 0 else { throw Self.failure() }
                defer { close(fd) }
                try treeWrite("receipt.json", parent: fd, bytes: JSONEncoder().encode(candidate), mode: 0o444)
                guard fchmod(fd, 0o755) == 0, fsync(fd) == 0,
                      rename(stage.path, final.path) == 0, fsync(rack) == 0 else { throw Self.failure() }
            } else {
                try package.verify(final.appendingPathComponent(package.bundleName))
                guard try bundleReceipt(package, candidate.digest) == candidate else { throw InstallError.message("Invalid \(package.rawValue) generation receipt.") }
            }
            if let alias = package.alias { try replacePublicLink("bin/" + alias, target: package.rawValue) }
            try replacePublicLink("bin/" + package.rawValue, target: package.link(candidate.digest))
            return "Installed \(package.rawValue) \(candidate.version) at /opt/bru/bin/\(package.rawValue)."
        }
    }
}
