import Foundation
import Darwin
import Security

extension InstallationStore {
    public func installBundledCLI() throws {
        let source = URL(fileURLWithPath: "/Applications/IrnBru.app/Contents/MacOS/bru")
        try installCLI(source: source, verify: Self.verifyCLI)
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

    func installCLI(source: URL, verify: (URL) throws -> Void) throws {
        try locked {
            let fd = open(source.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw Self.failure() }
            defer { close(fd) }
            var input = stat()
            guard fstat(fd, &input) == 0, input.st_mode & S_IFMT == S_IFREG,
                  input.st_size > 0, input.st_size <= Self.cliSizeLimit else { throw InstallError.message("Invalid bundled bru command.") }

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
                    if existing.st_dev == input.st_dev && existing.st_ino == input.st_ino { return }
                    if existing.st_size == input.st_size {
                        let bytes = try Self.cliBytes(fd, size: input.st_size)
                        if try bytes == Self.cliBytes(installed, size: existing.st_size) { return }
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
            try verify(base.appendingPathComponent("bin/" + entry))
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
