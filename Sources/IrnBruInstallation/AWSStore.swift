import Foundation
import Darwin
import Security

// The original installation receipt stays with the immutable vendor tree.
// A launcher refresh publishes its own receipt atomically alongside bin/aws.
private struct AWSLauncherReceipt: Codable {
    let version: Int
    let digest: String
}

private struct AWSReceipt: Codable {
    let format: Int
    let manifest: Data
    var launcherDigest: String
    var launcherVersion: Int?
    var digest: String {
        AWSCatalog.combinedDigest(manifest: TreeManifest.hash(manifest), launcher: launcherDigest)
    }

    func catalog(manifest: TreeManifest) -> Catalog {
        Catalog(digest: digest, version: manifest.version, size: manifest.files.reduce(0) { $0 + $1.size })
    }
}

extension InstallationStore {
    public func awsState() throws -> InstallationState {
        try locked {
            let tree = try packageDirectory("awscli"); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            let directory = try awsActive(bin)
            let installed = try directory.map { directory in
                let (receipt, manifest) = try verifiedAWSGeneration(directory, tree: tree)
                return receipt.catalog(manifest: manifest)
            }
            var state = InstallationState(installed: installed, candidate: AWSCatalog.candidate, requiresNewerVersion: true)
            if let directory {
                state.installedDirectory = base.appendingPathComponent("pkg/awscli/" + directory).path
                var info = stat()
                if fstatat(tree, directory, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                    state.installedAt = Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec))
                }
            }
            return state
        }
    }
    public func publishAWS(source: URL, manifest data: Data, launcher: Data, replacing previous: String?, isRunning: (String) throws -> Bool) throws -> String {
        _ = try Self.reviewedAWSLauncherDigest(launcher)
        let manifest = try TreeManifest.decode(data, digest: AWSCatalog.manifestDigest)
        return try publishAWS(source: source, data: data, manifest: manifest, digest: AWSCatalog.manifestDigest, launcher: launcher, previous: previous, isRunning: isRunning)
    }

    public func refreshAWSLauncher(_ bundledLauncher: () throws -> Data, isRunning: (String) throws -> Bool) throws {
        try locked {
            let bin = try directory("bin", at: root); defer { close(bin) }
            guard let active = try awsActive(bin, ignoringUnmanaged: true) else { return }
            let tree = try packageDirectory("awscli", create: false); defer { close(tree) }
            let (installed, _) = try readAWSReceipt(active, tree: tree)
            guard (installed.launcherVersion ?? 0) < AWSLauncherPin.version else { return }

            let launcher = try bundledLauncher()
            let receipt = AWSLauncherReceipt(version: AWSLauncherPin.version, digest: try Self.reviewedAWSLauncherDigest(launcher))
            let generation = try treeParent([active, "bin"], root: tree, create: false, protected: true)
            defer { close(generation) }
            let directory = base.appendingPathComponent("pkg/awscli/\(active)")
            let stage = ".launcher-" + UUID().uuidString
            guard mkdirat(generation, stage, 0o700) == 0 else { throw Self.failure() }
            let staged = directory.appendingPathComponent(stage)
            defer { try? FileManager.default.removeItem(at: staged) }
            let commands = try treeParent([stage, "aws"], root: generation, create: false, protected: true)
            defer { close(commands) }
            try treeWrite("aws", parent: commands, bytes: launcher, mode: 0o555)
            try Self.verifyAWSLauncherSignature(staged.appendingPathComponent("aws"))
            try treeWrite("launcher.json", parent: commands, bytes: JSONEncoder().encode(receipt), mode: 0o444)
            guard fchmod(commands, 0o755) == 0, fsync(commands) == 0 else { throw Self.failure() }
            guard try !isRunning(directory.path) else { return }
            guard renameatx_np(generation, stage, generation, "bin", UInt32(RENAME_SWAP)) == 0,
                  fsync(generation) == 0 else { throw Self.failure() }
        }
    }

    private static func reviewedAWSLauncherDigest(_ launcher: Data) throws -> String {
        guard launcher.count == AWSCatalog.launcherSize, TreeManifest.hash(launcher) == AWSCatalog.launcherDigest else {
            throw InstallError.message("AWS launcher differs from reviewed catalog.")
        }
        return AWSCatalog.launcherDigest
    }

    // Internal seam for filesystem tests; no caller-supplied verifier crosses IPC.
    func publishAWS(source: URL, data: Data, manifest: TreeManifest, digest: String, launcher: Data,
                    launcherVersion: Int = AWSLauncherPin.version, previous: String?, isRunning: (String) throws -> Bool) throws -> String {
        guard try TreeManifest.decode(data, digest: digest) == manifest else { throw InstallError.message("AWS manifest changed.") }
        let receipt = AWSReceipt(format: 1, manifest: data, launcherDigest: TreeManifest.hash(launcher), launcherVersion: launcherVersion)
        let generationID = receipt.digest
        return try locked {
            let tree = try packageDirectory("awscli"); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            let active = try awsActive(bin)
            let installed = try active.map { try verifiedAWSGeneration($0, tree: tree) }
            guard installed?.0.digest == previous, previous != generationID else { throw InstallError.message("AWS installation changed. Refresh before continuing.") }
            if let active, let (installedReceipt, installedManifest) = installed {
                let state = InstallationState(installed: installedReceipt.catalog(manifest: installedManifest),
                                              candidate: receipt.catalog(manifest: manifest), requiresNewerVersion: true)
                guard state.updateAvailable else { throw InstallError.message("AWS CLI is already current.") }
                guard try !isRunning(base.appendingPathComponent("pkg/awscli/" + active).path) else { throw InstallError.message("Update deferred while AWS CLI is running.") }
            }
            try activateAWS(receipt, manifest: manifest, launcher: launcher, tree: tree, bin: bin,
                            previous: active, isRunning: isRunning, source: source)
            return "Installed · \(manifest.version)"
        }
    }

    private func activateAWS(_ receipt: AWSReceipt, manifest: TreeManifest, launcher: Data, tree: Int32, bin: Int32,
                             previous: String?, isRunning: (String) throws -> Bool, source: URL) throws {
        let directory = try selectInstallDirectory(version: manifest.version) { candidate in
            guard try installDirectoryExists(candidate, in: tree) else { return nil }
            return try readAWSReceipt(candidate, tree: tree).0.digest == receipt.digest
        }
        if try installDirectoryExists(directory, in: tree) {
            guard try awsManifest(directory, tree: tree) == manifest else { throw InstallError.message("AWS candidate differs from catalog.") }
        } else {
            let stage = ".stage-" + UUID().uuidString
            guard mkdirat(tree, stage, 0o700) == 0 else { throw Self.failure() }
            let staged = base.appendingPathComponent("pkg/awscli/\(stage)")
            defer { try? FileManager.default.removeItem(at: staged) }
            let destination = openat(tree, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard destination >= 0 else { throw Self.failure() }; defer { close(destination) }
            let vendor = try self.directory("vendor", at: destination); defer { close(vendor) }
            let sourceFD = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard sourceFD >= 0 else { throw Self.failure() }; defer { close(sourceFD) }
            for file in manifest.files {
                let parts = file.path.split(separator: "/").map(String.init)
                let inputParent = try treeParent(parts, root: sourceFD, create: false, protected: false)
                defer { close(inputParent) }
                let bytes = try treeRead(parts.last!, parent: inputParent, size: file.size, mode: nil)
                guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("AWS payload failed integrity verification: \(file.path)") }
                let outputParent = try treeParent(parts, root: vendor, create: true, protected: true)
                defer { close(outputParent) }
                try treeWrite(parts.last!, parent: outputParent, bytes: bytes, mode: file.executable ? 0o555 : 0o444)
                if file.native { try Self.verifyAWSNative(staged.appendingPathComponent("vendor/\(file.path)")) }
            }
            let commands = try self.directory("bin", at: destination); defer { close(commands) }
            try treeWrite("aws", parent: commands, bytes: launcher, mode: 0o555)
            try Self.verifyAWSLauncherSignature(staged.appendingPathComponent("bin/aws"))
            try treeWrite("receipt.json", parent: destination, bytes: JSONEncoder().encode(receipt), mode: 0o444)
            guard fsync(vendor) == 0, fsync(commands) == 0, fchmod(destination, 0o755) == 0, fsync(destination) == 0,
                  renameat(tree, stage, tree, directory) == 0 else { throw Self.failure() }
            _ = fsync(tree)
        }
        if let previous { guard try !isRunning(base.appendingPathComponent("pkg/awscli/" + previous).path) else { throw InstallError.message("Update deferred while AWS CLI is running.") } }
        guard try awsActive(bin) == previous else { throw InstallError.message("AWS command changed during installation.") }
        let next = ".aws-next-" + UUID().uuidString
        guard symlinkat("../pkg/awscli/\(directory)/bin/aws", bin, next) == 0 else { throw Self.failure() }
        defer { _ = unlinkat(bin, next, 0) }
        guard renameat(bin, next, bin, "aws") == 0 else { throw Self.failure() }
        _ = fsync(bin)
    }
    func awsActive(_ bin: Int32, ignoringUnmanaged: Bool = false) throws -> String? {
        var info = stat()
        if fstatat(bin, "aws", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else {
            if ignoringUnmanaged { return nil }
            throw InstallError.message("Unsafe AWS command link.")
        }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = readlinkat(bin, "aws", &bytes, bytes.count)
        guard count > 0, count < bytes.count else { throw Self.failure() }
        let target = String(decoding: bytes.prefix(count), as: UTF8.self)
        let directory = String(target.dropFirst("../pkg/awscli/".count).dropLast("/bin/aws".count))
        guard PreparedGeneration.component(directory), target == "../pkg/awscli/\(directory)/bin/aws" else {
            if ignoringUnmanaged { return nil }
            throw InstallError.message("Unmanaged AWS command link.")
        }
        return directory
    }
    func awsManifest(_ directory: String, tree: Int32) throws -> TreeManifest {
        try verifiedAWSGeneration(directory, tree: tree).1
    }

    func awsInstalledCatalog(_ directory: String, tree: Int32) throws -> Catalog {
        let (receipt, manifest) = try verifiedAWSGeneration(directory, tree: tree)
        return receipt.catalog(manifest: manifest)
    }

    private func readAWSReceipt(_ directory: String, tree: Int32) throws -> (AWSReceipt, TreeManifest) {
        guard PreparedGeneration.component(directory) else { throw InstallError.message("Invalid AWS generation.") }
        let generation = try treeParent([directory, "receipt.json"], root: tree, create: false, protected: true)
        defer { close(generation) }
        let data = try treeRead("receipt.json", parent: generation, size: nil, mode: 0o444, limit: 6 * 1024 * 1024)
        var receipt = try JSONDecoder().decode(AWSReceipt.self, from: data)
        guard receipt.format == 1, (receipt.launcherVersion ?? 1) > 0,
              Catalog.validDigest(receipt.launcherDigest) else { throw InstallError.message("Invalid AWS receipt.") }
        let commands = try treeParent(["bin", "aws"], root: generation, create: false, protected: true)
        defer { close(commands) }
        var info = stat()
        if fstatat(commands, "launcher.json", &info, AT_SYMLINK_NOFOLLOW) == 0 {
            let bytes = try treeRead("launcher.json", parent: commands, size: nil, mode: 0o444, limit: 1024)
            let launcher = try JSONDecoder().decode(AWSLauncherReceipt.self, from: bytes)
            guard launcher.version > (receipt.launcherVersion ?? 0), Catalog.validDigest(launcher.digest) else {
                throw InstallError.message("Invalid AWS launcher receipt.")
            }
            receipt.launcherDigest = launcher.digest
            receipt.launcherVersion = launcher.version
        } else if errno != ENOENT { throw Self.failure() }
        let manifest = try TreeManifest.decode(receipt.manifest, digest: TreeManifest.hash(receipt.manifest))
        guard receipt.catalog(manifest: manifest).matchesInstallDirectory(directory) else { throw InstallError.message("Invalid AWS receipt directory.") }
        return (receipt, manifest)
    }

    private func verifiedAWSGeneration(_ directory: String, tree: Int32) throws -> (AWSReceipt, TreeManifest) {
        let (receipt, manifest) = try readAWSReceipt(directory, tree: tree)
        let generation = try treeParent([directory, "entry"], root: tree, create: false, protected: true)
        defer { close(generation) }
        let vendor = try treeParent(["vendor", "entry"], root: generation, create: false, protected: true); defer { close(vendor) }
        for file in manifest.files {
            let parts = file.path.split(separator: "/").map(String.init)
            let parent = try treeParent(parts, root: vendor, create: false, protected: true)
            defer { close(parent) }
            let bytes = try treeRead(parts.last!, parent: parent, size: file.size, mode: file.executable ? 0o555 : 0o444)
            guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("AWS generation integrity failed.") }
            if file.native { try Self.verifyAWSNative(base.appendingPathComponent("pkg/awscli/\(directory)/vendor/\(file.path)")) }
        }
        let commands = try treeParent(["bin", "aws"], root: generation, create: false, protected: true); defer { close(commands) }
        let launcher = try treeRead("aws", parent: commands, size: nil, mode: 0o555, limit: 128 * 1024 * 1024)
        guard TreeManifest.hash(launcher) == receipt.launcherDigest else { throw InstallError.message("AWS launcher integrity failed.") }
        try Self.verifyAWSLauncherSignature(base.appendingPathComponent("pkg/awscli/\(directory)/bin/aws"))
        return (receipt, manifest)
    }
    public static func validateAWSExecutable(_ path: String) throws { try validateAWSPath(path, suffix: "/vendor/aws") }
    public static func validateAWSLauncher(_ path: String) throws { try validateAWSPath(path, suffix: "/bin/aws") }
    private static func validateAWSPath(_ path: String, suffix: String) throws {
        let prefix = "/opt/bru/pkg/awscli/"
        guard path.hasPrefix(prefix), path.hasSuffix(suffix) else { throw InstallError.message("Not a managed AWS Target.") }
        let directory = String(path.dropFirst(prefix.count).dropLast(suffix.count))
        guard PreparedGeneration.component(directory) else { throw InstallError.message("Invalid AWS generation path.") }
        let store = try InstallationStore(base: URL(fileURLWithPath: "/opt/bru"), owner: 0, catalog: .current, verify: Catalog.verifySignature, create: false)
        let tree = try store.packageDirectory("awscli", create: false); defer { close(tree) }
        // Publication verifies the entire payload. On launch, check the protected path
        // to the executable; the helper separately authenticates the live process.
        let parts = [directory] + suffix.split(separator: "/").map(String.init)
        let parent = try store.treeParent(parts, root: tree, create: false, protected: true)
        defer { close(parent) }
        let fd = openat(parent, "aws", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == store.owner,
              info.st_mode & 0o7777 == 0o555, info.st_nlink == 1, Self.hasNoACL(fd) else {
            throw InstallError.message("Unsafe installed AWS executable.")
        }
    }
    func treeParent(_ parts: [String], root: Int32, create: Bool, protected: Bool) throws -> Int32 {
        var fd = dup(root)
        guard fd >= 0 else { throw Self.failure() }
        do {
            for part in parts.dropLast() {
                let next: Int32
                if create { next = try directory(part, at: fd) }
                else {
                    next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                    guard next >= 0 else { throw Self.failure() }
                }
                close(fd); fd = next
                if protected { try validateDirectory(fd) }
            }
            return fd
        } catch { close(fd); throw error }
    }
    func treeRead(_ name: String, parent: Int32, size: Int?, mode: mode_t?, limit: Int = 4 * 1024 * 1024) throws -> Data {
        let (file, length) = try openTreeFile(name, parent: parent, size: size, mode: mode, limit: limit)
        let data = try file.read(upToCount: length + 1) ?? Data()
        guard data.count == length else { throw InstallError.message("Distribution file changed during read.") }
        return data
    }
    func openTreeFile(_ name: String, parent: Int32, size: Int?, mode: mode_t?, allowSetUID: Bool = false, limit: Int = 4 * 1024 * 1024) throws -> (FileHandle, Int) {
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.failure() }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= (size ?? limit),
              size.map({ info.st_size == $0 }) ?? true else { throw InstallError.message("Unsafe distribution file.") }
        if let mode {
            let actual = info.st_mode & 0o7777
            guard info.st_uid == owner, Self.hasNoACL(fd) else {
                throw InstallError.message("Unsafe owner or access control list on installed resource \(name).")
            }
            guard actual == mode || (allowSetUID && mode == 0o555 && actual == 0o4555) else {
                throw InstallError.message("Unsafe permissions on installed resource \(name). Expected \(String(mode, radix: 8)), found \(String(actual, radix: 8)).")
            }
        }
        return (file, Int(info.st_size))
    }
    func treeWrite(_ name: String, parent: Int32, bytes: Data, mode: mode_t) throws {
        let fd = openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Self.failure() }; defer { close(fd) }
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: bytes)
        guard fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw Self.failure() }
    }
    public static func verifyAWSNative(_ url: URL) throws {
        let text = "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"94KV3E626L\""
        var requirement: SecRequirement?, code: SecStaticCode?, info: CFDictionary?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], let flags = info[kSecCodeInfoFlags as String] as? UInt32, flags & 0x10000 != 0 else { throw InstallError.message("AWS vendor signature or runtime protection is invalid.") }
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]
        for key in ["com.apple.security.get-task-allow", "com.apple.security.cs.allow-dyld-environment-variables", "com.apple.security.cs.disable-library-validation", "com.apple.security.cs.disable-executable-page-protection", "com.apple.security.cs.debugger"] {
            guard entitlements[key] == nil else { throw InstallError.message("Unsafe AWS runtime entitlement.") }
        }
    }
    private static func verifyAWSLauncherSignature(_ url: URL) throws {
        var requirement: SecRequirement?, code: SecStaticCode?, info: CFDictionary?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.aws-launcher\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], let flags = info[kSecCodeInfoFlags as String] as? UInt32, flags & 0x10000 != 0,
              (info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).isEmpty else { throw InstallError.message("Invalid AWS launcher signature or runtime protections.") }
    }
}
