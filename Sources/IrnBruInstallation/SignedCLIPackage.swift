import Foundation
import Security

public enum SignedCLIPackage: String, CaseIterable, Sendable {
    case gcloud, cf, fly, az, doctl, vercel, firebase, supabase, railway, keyring
    public var catalog: Catalog { release.catalog }
    public var codeHash: String { release.codeHash }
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
    // The root installer establishes these invariants before exposing a generation.
    func validateBundlePermissions(_ bundle: URL) throws {
        guard let resolvedRoot = realpath(bundle.path, nil) else { throw Self.failure() }
        defer { free(resolvedRoot) }
        let root = String(cString: resolvedRoot)
        func inspect(_ url: URL) throws {
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_uid == owner else { throw Self.failure() }
            if info.st_mode & S_IFMT == S_IFLNK {
                let link = try FileManager.default.destinationOfSymbolicLink(atPath: url.path)
                guard url != bundle, !link.hasPrefix("/"), let resolved = realpath(url.path, nil) else {
                    throw InstallError.message("Invalid link in signed CLI bundle.")
                }
                defer { free(resolved) }
                // Even a link which resolves back inside today must never traverse a
                // mutable directory outside the generation.
                var depth = url.deletingLastPathComponent().pathComponents.count - bundle.pathComponents.count
                for part in link.split(separator: "/") {
                    if part == ".." { depth -= 1 } else if part != "." { depth += 1 }
                    guard depth >= 0 else { throw InstallError.message("A signed CLI resource link leaves its bundle.") }
                }
                guard String(cString: resolved).hasPrefix(root + "/") else {
                    throw InstallError.message("A signed CLI resource link leaves its bundle.")
                }
                return
            }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            guard directory || info.st_mode & S_IFMT == S_IFREG, info.st_mode & 0o7022 == 0 else {
                throw InstallError.message("Unsafe permissions in signed CLI bundle.")
            }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure() }
            let safe = Self.hasNoACL(fd)
            close(fd)
            guard safe else { throw InstallError.message("Unexpected ACL in signed CLI bundle.") }
            if directory {
                for child in try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
                    try inspect(child)
                }
            }
        }
        try inspect(bundle)
    }

    func activeBundle(_ package: SignedCLIPackage) throws -> Catalog? {
        if package == .cf, try publicLink("opt/cf") != nil { return nil }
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

    public func publishBundle(_ package: SignedCLIPackage, archive: Data, replacing: String?, allowRunning: Bool = false) throws -> String {
        let candidate = package.catalog
        try candidate.validate(archive, requestedDigest: candidate.digest)
        return try locked {
            if package == .cf, try publicLink("opt/cf") != nil {
                throw InstallError.message("cloudflare-cli conflicts with cf. Uninstall cf first.")
            }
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
                let bundle = stage.appendingPathComponent(package.bundleName)
                try validateBundlePermissions(bundle)
                try package.verify(bundle)
                let fd = open(stage.path, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                guard fd >= 0 else { throw Self.failure() }
                defer { close(fd) }
                try treeWrite("receipt.json", parent: fd, bytes: JSONEncoder().encode(candidate), mode: 0o444)
                guard fchmod(fd, 0o755) == 0, fsync(fd) == 0,
                      rename(stage.path, final.path) == 0, fsync(rack) == 0 else { throw Self.failure() }
            } else {
                let bundle = final.appendingPathComponent(package.bundleName)
                try validateBundlePermissions(bundle)
                try package.verify(bundle)
                guard try bundleReceipt(package, candidate.digest) == candidate else { throw InstallError.message("Invalid \(package.rawValue) generation receipt.") }
            }
            if let replacing, try Self.hasRunningProcesses(in: parent.appendingPathComponent(replacing)), !allowRunning {
                throw InstallError.message(package.rawValue + " is running. Retry the upgrade or use bru upgrade --allow-running.")
            }
            if let alias = package.alias { try replacePublicLink("bin/" + alias, target: package.rawValue) }
            try replacePublicLink("bin/" + package.rawValue, target: package.link(candidate.digest))
            let name = ManagedPackage(rawValue: package.rawValue)?.packageName ?? package.rawValue
            return "Installed \(name) \(candidate.version) at /opt/bru/bin/\(package.rawValue)."
        }
    }
}
