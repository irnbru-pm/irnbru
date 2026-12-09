import Foundation
import Darwin
import Security

extension InstallationStore {
    public func installBundledCLI() throws {
        let source = URL(fileURLWithPath: "/Applications/IrnBru.app/Contents/MacOS/bru")
        try installCLI(source: source, verify: Self.verifyCLI, version: Self.cliVersion)
        let system = open("/private", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard system >= 0 else { throw Self.failure() }
        defer { close(system) }
        try ensureShellPath(in: system)
    }

    func ensureShellPath(in system: Int32) throws {
        try validateDirectory(system)
        let etc = openat(system, "etc", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard etc >= 0 else { throw Self.failure() }
        defer { close(etc) }
        try validateDirectory(etc)
        let paths = try directory("paths.d", at: etc)
        defer { close(paths) }

        let contents = Data("/opt/bru/bin\n".utf8)
        let entry = openat(paths, "bru", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if entry >= 0 {
            defer { close(entry) }
            var info = stat()
            guard fstat(entry, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_uid == owner, info.st_mode & 0o022 == 0, Self.hasNoACL(entry),
                  info.st_size == contents.count, try Self.cliBytes(entry, size: info.st_size) == contents else {
                throw InstallError.message("Existing /etc/paths.d/bru is unsafe or contains another path.")
            }
            if info.st_mode & 0o444 != 0o444 {
                guard info.st_nlink == 1 else { throw InstallError.message("Refusing to change a linked /etc/paths.d/bru.") }
                guard fchmod(entry, 0o644) == 0 else { throw Self.failure() }
            }
            return
        }
        guard errno == ENOENT else { throw InstallError.message("Cannot open /etc/paths.d/bru safely.") }

        let temporary = ".bru-" + UUID().uuidString
        defer { unlinkat(paths, temporary, 0) }
        try treeWrite(temporary, parent: paths, bytes: contents, mode: 0o644)
        guard renameatx_np(paths, temporary, paths, "bru", UInt32(RENAME_EXCL)) == 0,
              fsync(paths) == 0 else { throw Self.failure() }
    }

    static func verifyCLI(_ url: URL) throws {
        var code: SecStaticCode?, requirement: SecRequirement?
        let rule = "identifier \"dev.mxcl.irnbru.bru\" and anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
            throw InstallError.message("The bundled bru command could not be verified. Reinstall IrnBru.")
        }
    }

    private static func cliVersion(_ url: URL) throws -> Int? {
        var code: SecStaticCode?
        var information: CFDictionary?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else {
            throw InstallError.message("Could not read the signed bru version.")
        }
        let plist = (information as? [String: Any])?[kSecCodeInfoPList as String] as? [String: Any]
        guard let value = plist?["IrnBruComponentVersion"] else { return nil }
        guard let version = value as? Int, version > 0 else {
            throw InstallError.message("Invalid signed bru version.")
        }
        return version
    }

    /// Inspect the installed paths without creating directories or taking the install lock.
    public static func cliSetupChecks() -> [String: Bool] {
        func check(_ path: String, type: mode_t, inspect: (Int32, stat) throws -> Bool) -> Bool {
            let fd = open(path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == type, info.st_uid == 0,
                  info.st_mode & 0o022 == 0, hasNoACL(fd) else { return false }
            return (try? inspect(fd, info)) == true
        }
        let prefix = check("/opt/bru", type: S_IFDIR) { _, _ in true }
        let paths = check("/private/etc/paths.d/bru", type: S_IFREG) { fd, info in
            let expected = Data("/opt/bru/bin\n".utf8)
            guard info.st_mode & 0o444 == 0o444, info.st_size == expected.count else { return false }
            return try cliBytes(fd, size: info.st_size) == expected
        }
        let cli = "/opt/bru/bin/bru"
        let current = check(cli, type: S_IFREG) { fd, info in
            guard [0o555, 0o755].contains(info.st_mode & 0o7777),
                  info.st_size > 0, info.st_size <= cliSizeLimit else { return false }
            try verifyCLI(URL(fileURLWithPath: cli))
            let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/bru")
            if let expected = try cliVersion(bundled) {
                return try (cliVersion(URL(fileURLWithPath: cli)) ?? 0) >= expected
            }
            return try cliBytes(fd, size: info.st_size) == Data(contentsOf: bundled, options: .mappedIfSafe)
        }
        return ["prefix": prefix, "paths": paths, "cli": current]
    }

    private static let cliSizeLimit = 64 * 1024 * 1024

    private func protectedCLI(_ fd: Int32, _ info: stat) -> Bool {
        info.st_uid == owner && info.st_mode & S_IFMT == S_IFREG &&
        [0o555, 0o755].contains(info.st_mode & 0o7777) && Self.hasNoACL(fd)
    }

    func validatePublicCLI() throws {
        let bin = openat(root, "bin", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard bin >= 0 else { throw Self.failure() }
        defer { close(bin) }
        try validateDirectory(bin)
        let fd = openat(bin, "bru", O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, protectedCLI(fd, info) else { throw InstallError.message("Unsafe installed bru command.") }
        try Self.verifyCLI(base.appendingPathComponent("bin/bru"))
    }

    func installCLI(source: URL, verify: (URL) throws -> Void, version: (URL) throws -> Int? = { _ in nil }) throws {
        try locked {
            let fd = open(source.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure() }
            defer { close(fd) }
            var input = stat()
            guard fstat(fd, &input) == 0, input.st_mode & S_IFMT == S_IFREG,
                  input.st_size > 0, input.st_size <= Self.cliSizeLimit else { throw InstallError.message("Invalid bundled bru command.") }

            try verify(source)
            let candidateVersion = try version(source)
            let bin = try directory("bin", at: root)
            defer { close(bin) }
            let publicURL = base.appendingPathComponent("bin/bru")
            var existing = stat()
            if fstatat(bin, "bru", &existing, AT_SYMLINK_NOFOLLOW) == 0 {
                if existing.st_mode & S_IFMT == S_IFREG {
                    let installed = openat(bin, "bru", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
                    guard installed >= 0 else { throw Self.failure() }
                    defer { close(installed) }
                    guard protectedCLI(installed, existing) else { throw InstallError.message("Unsafe existing bru command.") }
                    try verify(publicURL) // Only replace a previous IrnBru CLI.
                    if let candidateVersion {
                        if try (version(publicURL) ?? 0) >= candidateVersion { return }
                    } else {
                        if existing.st_dev == input.st_dev && existing.st_ino == input.st_ino { return }
                        if existing.st_size == input.st_size {
                            let bytes = try Self.cliBytes(fd, size: input.st_size)
                            if try bytes == Self.cliBytes(installed, size: existing.st_size) { return }
                        }
                    }
                } else {
                    let target = try publicLink("bin/bru")
                    let parts = target?.components(separatedBy: "/") ?? []
                    let legacy = (parts.count == 5 && parts.prefix(3).elementsEqual(["..", "pkg", "bru"]) && Catalog.validDigest(parts[3]) && parts[4] == "bru")
                        || (parts.count == 4 && parts.prefix(2).elementsEqual(["..", "cli"]) && Catalog.validDigest(parts[2]) && parts[3] == "bru")
                    guard target == source.path || legacy else { throw InstallError.message("Existing unrelated bru command.") }
                }
            } else if errno != ENOENT { throw Self.failure() }

            let stage = ".bru-" + UUID().uuidString
            guard mkdirat(bin, stage, 0o700) == 0 else { throw Self.failure() }
            defer { unlinkat(bin, stage, AT_REMOVEDIR) }
            let entry = stage + "/bru"
            defer { unlinkat(bin, entry, 0) }

            if protectedCLI(fd, input), linkat(AT_FDCWD, source.path, bin, entry, 0) == 0 {
                // linkat names the source again. Prove it linked the pinned, protected inode.
                var linked = stat()
                guard fstatat(bin, entry, &linked, AT_SYMLINK_NOFOLLOW) == 0,
                      linked.st_dev == input.st_dev, linked.st_ino == input.st_ino else {
                    throw InstallError.message("Bundled bru changed during installation.")
                }
            } else {
                let bytes = try Self.cliBytes(fd, size: input.st_size)
                let copy = openat(bin, entry, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                guard copy >= 0 else { throw Self.failure() }
                defer { close(copy) }
                try FileHandle(fileDescriptor: copy, closeOnDealloc: false).write(contentsOf: bytes)
                guard fchmod(copy, 0o555) == 0, fsync(copy) == 0 else { throw Self.failure() }
            }
            let staged = base.appendingPathComponent("bin/" + entry)
            try verify(staged)
            guard try version(staged) == candidateVersion else { throw InstallError.message("Bundled bru version changed.") }
            guard renameat(bin, entry, bin, "bru") == 0, fsync(bin) == 0 else { throw Self.failure() }
        }
    }

    private static func cliBytes(_ fd: Int32, size: off_t) throws -> Data {
        guard lseek(fd, 0, SEEK_SET) == 0 else { throw Self.failure() }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: Int(size) + 1) ?? Data()
        guard data.count == size else { throw InstallError.message("bru changed during installation.") }
        return data
    }
}
