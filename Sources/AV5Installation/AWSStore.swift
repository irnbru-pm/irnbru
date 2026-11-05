import Foundation
import Darwin
import Security

extension InstallationStore {
    public func withAWSOperation<T>(_ action: () throws -> T) throws -> T {
        try locked(name: ".aws-operation-lock", action)
    }
    public func awsState() throws -> InstallationState {
        try locked {
            let tree = try directory("aws", at: root); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            let installed = try awsActive(bin).map { digest in
                let manifest = try awsManifest(digest, tree: tree)
                return Catalog(digest: digest, version: manifest.version, size: manifest.files.reduce(0) { $0 + $1.size })
            }
            return InstallationState(installed: installed, candidate: Catalog(digest: AWSCatalog.manifestDigest, version: AWSCatalog.version, size: 0))
        }
    }
    // Only the sealed, compiled-in manifest can authorize publication. Source bytes
    // are untrusted until independently hashed in the root-owned staging directory.
    public func publishAWS(source: URL, manifest data: Data, replacing previous: String?, isRunning: () throws -> Bool) throws -> String {
        let digest = AWSCatalog.manifestDigest
        let manifest = try TreeManifest.decode(data, digest: digest)
        return try publishAWS(source: source, data: data, manifest: manifest, digest: digest, previous: previous, isRunning: isRunning)
    }
    func publishAWS(source: URL, data: Data, manifest: TreeManifest, digest: String, previous: String?, isRunning: () throws -> Bool) throws -> String {
        _ = try TreeManifest.decode(data, digest: digest)
        return try locked {
            let tree = try directory("aws", at: root); defer { close(tree) }
            let bin = try directory("bin", at: root); defer { close(bin) }
            guard try awsActive(bin) == previous, previous != digest else { throw InstallError.message("AWS installation changed. Refresh before continuing.") }
            if let previous {
                _ = try awsManifest(previous, tree: tree)
                guard try !isRunning() else { throw InstallError.message("Update deferred while AWS CLI is running.") }
            }
            var info = stat()
            if fstatat(tree, digest, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard try awsManifest(digest, tree: tree) == manifest else { throw InstallError.message("AWS candidate differs from catalog.") }
            } else {
                guard errno == ENOENT else { throw Self.failure() }
                let stage = ".stage-" + UUID().uuidString
                guard mkdirat(tree, stage, 0o700) == 0 else { throw Self.failure() }
                let destination = openat(tree, stage, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard destination >= 0 else { throw Self.failure() }; defer { close(destination) }
                // Incomplete staging stays inaccessible to other users. Never remove
                // a published generation, including a late-deferred candidate.
                let sourceFD = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard sourceFD >= 0 else { throw Self.failure() }; defer { close(sourceFD) }
                for file in manifest.files {
                    let parts = file.path.split(separator: "/").map(String.init)
                    let inputParent = try treeParent(parts, root: sourceFD, create: false, protected: false)
                    defer { close(inputParent) }
                    let bytes = try treeRead(parts.last!, parent: inputParent, size: file.size, mode: nil)
                    guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("AWS payload failed integrity verification: \(file.path)") }
                    let outputParent = try treeParent(parts, root: destination, create: true, protected: true)
                    defer { close(outputParent) }
                    try treeWrite(parts.last!, parent: outputParent, bytes: bytes, mode: file.executable ? 0o555 : 0o444)
                    if file.native { try Self.verifyAWSNative(base.appendingPathComponent("aws/\(stage)/\(file.path)")) }
                }
                try treeWrite("receipt.json", parent: destination, bytes: data, mode: 0o444)
                guard fchmod(destination, 0o755) == 0, fsync(destination) == 0,
                      renameat(tree, stage, tree, digest) == 0 else { throw Self.failure() }
                _ = fsync(tree)
            }
            if previous != nil { guard try !isRunning() else { throw InstallError.message("Update deferred while AWS CLI is running.") } }
            guard try awsActive(bin) == previous else { throw InstallError.message("AWS command changed during publication.") }
            // aws is the signed AV launcher, which resolves this complete vendor tree.
            let next = ".aws-next-" + UUID().uuidString
            guard symlinkat("../aws/\(digest)/aws", bin, next) == 0 else { throw Self.failure() }
            defer { _ = unlinkat(bin, next, 0) }
            guard renameat(bin, next, bin, "aws-vendor") == 0 else { throw Self.failure() }
            _ = fsync(bin)
            return "Installed · \(manifest.version)"
        }
    }
    private func awsActive(_ bin: Int32) throws -> String? {
        var info = stat()
        if fstatat(bin, "aws-vendor", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return nil
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Unsafe AWS command link.") }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = readlinkat(bin, "aws-vendor", &bytes, bytes.count)
        guard count > 0, count < bytes.count else { throw Self.failure() }
        let target = String(decoding: bytes.prefix(count), as: UTF8.self)
        let digest = String(target.dropFirst(7).dropLast(4))
        guard Catalog.validDigest(digest), target == "../aws/\(digest)/aws" else { throw InstallError.message("Unmanaged AWS command link.") }
        return digest
    }
    private func awsManifest(_ digest: String, tree: Int32) throws -> TreeManifest {
        guard Catalog.validDigest(digest) else { throw InstallError.message("Invalid AWS generation.") }
        let generation = openat(tree, digest, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard generation >= 0 else { throw Self.failure() }; defer { close(generation) }
        try validateDirectory(generation)
        let data = try treeRead("receipt.json", parent: generation, size: nil, mode: 0o444)
        let manifest = try TreeManifest.decode(data, digest: digest)
        for file in manifest.files {
            let parts = file.path.split(separator: "/").map(String.init)
            let parent = try treeParent(parts, root: generation, create: false, protected: true)
            defer { close(parent) }
            let bytes = try treeRead(parts.last!, parent: parent, size: file.size, mode: file.executable ? 0o555 : 0o444)
            guard TreeManifest.hash(bytes) == file.digest else { throw InstallError.message("AWS generation integrity failed.") }
            if file.native { try Self.verifyAWSNative(base.appendingPathComponent("aws/\(digest)/\(file.path)")) }
        }
        return manifest
    }
    public static func validateAWSExecutable(_ path: String) throws {
        let prefix = "/opt/av/av5/aws/"
        guard path.hasPrefix(prefix), path.hasSuffix("/aws") else { throw InstallError.message("Not a managed AWS Target.") }
        let digest = String(path.dropFirst(prefix.count).dropLast(4))
        let store = try InstallationStore(base: URL(fileURLWithPath: "/opt/av/av5"), owner: 0, catalog: .current, verify: Catalog.verifySignature, create: false)
        let tree = openat(store.root, "aws", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard tree >= 0 else { throw Self.failure() }; defer { close(tree) }
        try store.validateDirectory(tree)
        _ = try store.awsManifest(digest, tree: tree)
    }
    private func treeParent(_ parts: [String], root: Int32, create: Bool, protected: Bool) throws -> Int32 {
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
    private func treeRead(_ name: String, parent: Int32, size: Int?, mode: mode_t?, limit: Int = 4 * 1024 * 1024) throws -> Data {
        let fd = openat(parent, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw Self.failure() }; defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= (size ?? limit),
              size.map({ info.st_size == $0 }) ?? true else { throw InstallError.message("Unsafe distribution file.") }
        if let mode {
            guard info.st_uid == owner, info.st_mode & 0o7777 == mode, Self.hasNoACL(fd) else { throw InstallError.message("Writable or unsafe installed resource.") }
        }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(info.st_size) + 1) ?? Data()
        guard data.count == info.st_size else { throw InstallError.message("Distribution file changed during read.") }
        return data
    }
    private func treeWrite(_ name: String, parent: Int32, bytes: Data, mode: mode_t) throws {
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
}

extension InstallationStore {
    public func installAWSLauncher(_ bytes: Data) throws {
        guard bytes.count == AWSCatalog.launcherSize, TreeManifest.hash(bytes) == AWSCatalog.launcherDigest else { throw InstallError.message("AWS launcher differs from reviewed catalog.") }
        try locked {
            let tree = try directory("aws-launchers", at: root); defer { close(tree) }
            let generation = try directory(AWSCatalog.launcherDigest, at: tree); defer { close(generation) }
            var info = stat()
            if fstatat(generation, "aws", &info, AT_SYMLINK_NOFOLLOW) != 0 {
                guard errno == ENOENT else { throw Self.failure() }
                try treeWrite("aws", parent: generation, bytes: bytes, mode: 0o555)
            }
            let path = base.appendingPathComponent("aws-launchers/\(AWSCatalog.launcherDigest)/aws")
            let found = try treeRead("aws", parent: generation, size: AWSCatalog.launcherSize, mode: 0o555)
            guard TreeManifest.hash(found) == AWSCatalog.launcherDigest else { throw InstallError.message("AWS launcher integrity failed.") }
            try Self.verifyAWSLauncherSignature(path)
            let bin = try directory("bin", at: root); defer { close(bin) }
            if fstatat(bin, "aws", &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Existing aws command is not managed.") }
                var bytes = [UInt8](repeating: 0, count: 256)
                let count = readlinkat(bin, "aws", &bytes, bytes.count)
                guard count > 0, count < bytes.count else { throw Self.failure() }
                let target = String(decoding: bytes.prefix(count), as: UTF8.self)
                let digest = String(target.dropFirst("../aws-launchers/".count).dropLast(4))
                guard Catalog.validDigest(digest), target == "../aws-launchers/\(digest)/aws" else { throw InstallError.message("Existing aws command is not managed.") }
            } else { guard errno == ENOENT else { throw Self.failure() } }
            let link = ".aws-launcher-" + UUID().uuidString
            guard symlinkat("../aws-launchers/\(AWSCatalog.launcherDigest)/aws", bin, link) == 0 else { throw Self.failure() }
            defer { _ = unlinkat(bin, link, 0) }
            guard renameat(bin, link, bin, "aws") == 0 else { throw Self.failure() }
            _ = fsync(bin)
        }
    }
    public static func validateAWSLauncher(_ path: String) throws {
        let prefix = "/opt/av/av5/aws-launchers/"
        guard path.hasPrefix(prefix), path.hasSuffix("/aws") else { throw InstallError.message("Unmanaged AWS launcher.") }
        let digest = String(path.dropFirst(prefix.count).dropLast(4))
        guard Catalog.validDigest(digest) else { throw InstallError.message("Invalid AWS launcher generation.") }
        let store = try InstallationStore(base: URL(fileURLWithPath: String(path.dropLast(4))), owner: 0, catalog: .current, verify: Catalog.verifySignature, create: false)
        let data = try store.treeRead("aws", parent: store.root, size: nil, mode: 0o555, limit: 128 * 1024 * 1024)
        guard TreeManifest.hash(data) == digest else { throw InstallError.message("AWS launcher integrity failed.") }
        try verifyAWSLauncherSignature(URL(fileURLWithPath: path))
    }
    private static func verifyAWSLauncherSignature(_ url: URL) throws {
        var requirement: SecRequirement?, code: SecStaticCode?, info: CFDictionary?
        let text = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.aws-launcher\""
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let info = info as? [String: Any], let flags = info[kSecCodeInfoFlags as String] as? UInt32, flags & 0x10000 != 0,
              (info[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).isEmpty else { throw InstallError.message("Invalid AWS launcher signature or runtime protections.") }
    }
}

extension InstallationStore {
    public func awsLauncherDigest() throws -> String {
        let bin = try directory("bin", at: root); defer { close(bin) }
        var info = stat()
        if fstatat(bin, "aws", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Self.failure() }; return ""
        }
        guard info.st_uid == owner, info.st_mode & S_IFMT == S_IFLNK else { throw InstallError.message("Unmanaged AWS command.") }
        var bytes = [UInt8](repeating: 0, count: 256)
        let count = readlinkat(bin, "aws", &bytes, bytes.count)
        guard count > 0, count < bytes.count else { throw Self.failure() }
        let link = String(decoding: bytes.prefix(count), as: UTF8.self)
        let digest = String(link.dropFirst("../aws-launchers/".count).dropLast(4))
        guard Catalog.validDigest(digest), link == "../aws-launchers/\(digest)/aws" else { throw InstallError.message("Unmanaged AWS command.") }
        try Self.validateAWSLauncher(base.appendingPathComponent("aws-launchers/\(digest)/aws").path)
        return digest
    }
}
