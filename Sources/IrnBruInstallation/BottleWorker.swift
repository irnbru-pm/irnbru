import Foundation
import Darwin
import Security
import CProcessInfo

// One daemon-owned worker at a time. No caller-selected executable, path or environment.
public final class BottleWorker {
    public let id = UUID()
    public let source: URL
    public let batch: Bool
    public private(set) var skipped: [String: String] = [:]
    private let vendors: VendorCatalog
    private let workspace: URL
    private let account: uid_t
    private var nextResourceCheck = ContinuousClock.now
    private var process: pid_t = 0
    private var log: Int32 = -1
    private var lock: Int32 = -1
    private var approval: Int32 = -1
    private let store: InstallationStore
    public init(executable: URL, formula: String, inventory: Data, catalog: Data, package: PreparedPackage? = nil, batch: Bool = false) throws {
        vendors = try VendorCatalog(cms: catalog)
        self.batch = batch
        _ = try BottlePlan.requestedNames(formula)
        guard geteuid() == 0 else { throw BottlePlan.invalid() }
        guard let user = getpwnam("_irnbru_prepare"), user.pointee.pw_uid > 0, user.pointee.pw_uid < 500,
              user.pointee.pw_gid == user.pointee.pw_uid, String(cString: user.pointee.pw_dir) == "/var/empty",
              String(cString: user.pointee.pw_shell) == "/usr/bin/false" else {
            throw InstallError.message("The privileged helper could not validate its preparation account. Try updating the privileged helper.")
        }
        account = user.pointee.pw_uid
        let group = user.pointee.pw_gid
        try Self.verifyRelocationTools()
        workspace = URL(fileURLWithPath: "/private/var/lib/irnbru/jobs/\(id.uuidString)")
        source = workspace.appendingPathComponent("work/output")
        store = try InstallationStore(base: URL(fileURLWithPath: "/private/var/lib/irnbru"), owner: 0, catalog: .current, verify: { _ in })
        var ready = false
        defer {
            if !ready {
                if approval >= 0 { close(approval); approval = -1 }
                if log >= 0 { close(log); log = -1 }
                try? FileManager.default.removeItem(at: workspace)
                if lock >= 0 { close(lock); lock = -1 }
            }
        }
        lock = openat(store.root, ".worker-lock", O_RDONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        var lockInfo = stat()
        guard lock >= 0, fstat(lock, &lockInfo) == 0, lockInfo.st_uid == 0,
              lockInfo.st_mode & S_IFMT == S_IFREG, lockInfo.st_nlink == 1, lockInfo.st_mode & 0o777 == 0o600,
              InstallationStore.hasNoACL(lock), flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if lock >= 0 { close(lock); lock = -1 }
            throw InstallError.message("Another isolated preparation job is active.")
        }
        let jobs = try store.directory("jobs", at: store.root); defer { close(jobs) }
        guard fchmod(jobs, 0o711) == 0 else { throw InstallationStore.failure() }
        // The inherited lock proves no older preparation worker is still alive.
        // Only our root-owned UUID job directories are disposable here.
        let jobRoot = URL(fileURLWithPath: "/private/var/lib/irnbru/jobs")
        for name in try FileManager.default.contentsOfDirectory(atPath: jobRoot.path) {
            var metadata = stat()
            guard UUID(uuidString: name) != nil, fstatat(jobs, name, &metadata, AT_SYMLINK_NOFOLLOW) == 0,
                  metadata.st_uid == 0, metadata.st_mode & S_IFMT == S_IFDIR else { throw BottlePlan.invalid() }
            try FileManager.default.removeItem(at: jobRoot.appendingPathComponent(name))
        }
        let job = try store.directory(id.uuidString, at: jobs); defer { close(job) }
        guard fchmod(job, 0o711) == 0, mkdirat(job, "work", 0o700) == 0 else { throw InstallationStore.failure() }
        let work = openat(job, "work", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { throw InstallationStore.failure() }; defer { close(work) }
        try store.treeWrite("inventory.json", parent: work, bytes: inventory, mode: 0o444)
        if let package {
            guard formula == package.storeName else { throw BottlePlan.invalid() }
            let request = try package.requestData()
            try store.treeWrite(package.requestFile, parent: work, bytes: request, mode: 0o444)
        }
        guard fchown(work, account, group) == 0 else { throw InstallationStore.failure() }
        // Copy first, then verify in root-owned storage: mutable app paths cannot
        // substitute the worker between signature verification and execution.
        let input = open(executable.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw InstallError.message("Missing signed preparation worker; rebuild IrnBru.") }; defer { close(input) }
        var info = stat()
        guard fstat(input, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= 128 * 1024 * 1024 else { throw BottlePlan.invalid() }
        let bytes = try FileHandle(fileDescriptor: input, closeOnDealloc: false).read(upToCount: 128 * 1024 * 1024 + 1) ?? Data()
        guard bytes.count == info.st_size else { throw BottlePlan.invalid() }
        try store.treeWrite("worker", parent: job, bytes: bytes, mode: 0o555)
        let protectedWorker = workspace.appendingPathComponent("worker")
        try Self.verify(protectedWorker)
        log = openat(job, "worker.log", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard log >= 0 else { throw InstallationStore.failure() }
        var channel: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &channel) == 0 else { throw InstallationStore.failure() }
        defer { close(channel[0]) }
        approval = channel[1]
        guard fcntl(channel[0], F_SETFD, FD_CLOEXEC) == 0, fcntl(approval, F_SETFD, FD_CLOEXEC) == 0 else { throw InstallationStore.failure() }
        var noSignal: Int32 = 1
        guard setsockopt(approval, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw InstallationStore.failure() }
        process = av_spawn_package_worker(protectedWorker.path, workspace.appendingPathComponent("work").path, formula, account, group, log, lock, channel[0])
        guard process > 0 else { throw InstallError.message("Cannot launch isolated preparation worker.") }
        // Frame the signed snapshot before any approval bytes. The child verifies
        // it before starting resolution, without creating a file in the job.
        do {
            var timeout = timeval(tv_sec: 10, tv_usec: 0)
            guard setsockopt(approval, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout))) == 0
            else { throw InstallationStore.failure() }
            var length = UInt32(catalog.count).bigEndian
            try sendApproval(withUnsafeBytes(of: &length) { Data($0) } + catalog)
        } catch {
            stop()
            throw error
        }
        ready = true
    }
    deinit {
        stop()
        if log >= 0 { close(log) }
        try? FileManager.default.removeItem(at: workspace)
        if lock >= 0 { close(lock) }
    }
    public func stop() {
        if approval >= 0 { close(approval); approval = -1 }
        if process > 0 {
            _ = kill(-process, SIGKILL); _ = kill(process, SIGKILL)
            var status: Int32 = 0
            while waitpid(process, &status, 0) < 0 && errno == EINTR {}
            process = 0
        }
    }
    // Poll only; never block the cooperative executor on waitpid or pipe reads.
    public func completed() throws -> Bool {
        guard process > 0 else { throw InstallError.message("Preparation worker is no longer running.") }
        var exitInfo = siginfo_t()
        guard waitid(P_PID, id_t(process), &exitInfo, WEXITED | WNOHANG | WNOWAIT) == 0 else { throw InstallationStore.failure() }
        if exitInfo.si_pid == 0 {
            let now = ContinuousClock.now
            guard now >= nextResourceCheck else { return false }
            nextResourceCheck = now.advanced(by: .seconds(2))
            var logInfo = stat()
            guard fstat(log, &logInfo) == 0 else { throw InstallationStore.failure() }
            guard logInfo.st_size <= 2 << 30 else {
                stop(); throw InstallError.message("Preparation produced more than 2 GiB of log output.")
            }
            let footprint = av_package_worker_footprint(process)
            guard footprint >= 0, footprint <= 16 << 30 else {
                stop(); throw InstallError.message("Preparation memory exceeded 16 GiB or could not be inspected.")
            }
            return false
        }
        // Keep the exited child unreaped until group cleanup, so its PID cannot
        // be recycled into an unrelated process group between observation and kill.
        _ = kill(-process, SIGKILL)
        var status: Int32 = 0
        guard waitpid(process, &status, 0) == process else { throw InstallationStore.failure() }
        process = 0
        guard chmod(workspace.path, 0o700) == 0 else { throw InstallationStore.failure() }
        guard status == 0 else {
            _ = lseek(log, max(0, lseek(log, 0, SEEK_END) - 16384), SEEK_SET)
            let bytes = try FileHandle(fileDescriptor: log, closeOnDealloc: false).read(upToCount: 16384) ?? Data()
            let text = String(decoding: bytes, as: UTF8.self)
            throw InstallError.message(Self.failureMessage(status: status, output: text))
        }
        return true
    }
    static func failureMessage(status: Int32, output: String) -> String {
        let message = output.split(separator: "\n")
            .filter { !$0.hasPrefix("Staged ") && !$0.hasPrefix("Prepared ") }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if message.hasPrefix("Affected packages: ") { return message }
        if !message.contains("\n"), message == "No such formula." || message.hasPrefix("No such formula. Did you mean: ") {
            return message
        }
        if !message.isEmpty { return "Bottle preparation failed: \(message)" }
        return "Bottle preparation failed (worker status \(status))."
    }
    // Worker-supplied progress is display-only and never participates in approval.
    public func progress() throws -> String? {
        let work = open(workspace.appendingPathComponent("work").path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { return nil }; defer { close(work) }
        let data = try store.treeRead("progress.json", parent: work, size: nil, mode: nil, limit: 512)
        let message = try JSONDecoder().decode(String.self, from: data)
        guard message.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }) else { return nil }
        return message
    }
    public func resolved() throws -> ResolvedBottlePlan? {
        let work = open(workspace.appendingPathComponent("work").path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard work >= 0 else { throw InstallationStore.failure() }; defer { close(work) }
        var info = stat()
        if fstatat(work, "resolved.json", &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }; throw InstallationStore.failure()
        }
        return try ResolvedBottlePlan(data: store.treeRead("resolved.json", parent: work, size: nil, mode: nil, limit: 8 * 1024 * 1024), vendors: vendors)
    }
    private var downloadReviewIndex = 0
    public func downloadRequest() throws -> DownloadSizeRequest? {
        let dir = open(source.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else {
            if errno == ENOENT { return nil }
            throw InstallationStore.failure()
        }
        defer { close(dir) }
        var info = stat()
        let file = "download-review-\(downloadReviewIndex).json"
        if fstatat(dir, file, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return nil }
            throw InstallationStore.failure()
        }
        let bytes = try store.treeRead(file, parent: dir, size: nil, mode: nil, limit: 4 << 20)
        return try JSONDecoder().decode(DownloadSizeRequest.self, from: bytes)
    }

    public func approveDownload(_ request: DownloadSizeRequest) throws {
        var message = try JSONEncoder().encode(request)
        message.append(10)
        try sendApproval(message)
        downloadReviewIndex += 1
    }

    public func beginPreparation(selectedHooks: Set<String>) throws {
        guard approval >= 0 else { throw BottlePlan.invalid() }
        var message = Data([batch ? 3 : selectedHooks.isEmpty ? 1 : 2])
        if batch || !selectedHooks.isEmpty {
            message.append(try JSONEncoder().encode(selectedHooks.sorted()))
            message.append(10)
        }
        try sendApproval(message)
    }
    private func sendApproval(_ message: Data) throws {
        guard approval >= 0 else { throw BottlePlan.invalid() }
        guard message.count <= (4 << 20) + 1 else { throw BottlePlan.invalid() }
        try message.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                let n = write(approval, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw InstallationStore.failure() }
                sent += n
            }
        }
    }
    public func plan(requested: String, upgrading: Bool = false) throws -> BottlePlan {
        let receipts = try manifests(requested: requested)
        return try BottlePlan(requested: requested, manifests: Array(receipts.values), upgrading: upgrading)
    }

    package func manifests(requested: String) throws -> [String: Data] {
        guard process == 0 else { throw BottlePlan.invalid() }
        let filesystem = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard filesystem >= 0 else { throw InstallationStore.failure() }; defer { close(filesystem) }
        let root = try store.treeParent(Array(source.pathComponents.dropFirst()) + ["unused"], root: filesystem, create: false, protected: false)
        defer { close(root) }
        struct Marker: Decodable { let format: Int; let requested: [String]; let generations: [String: String]; let skipped: [String: String]? }
        let bytes = try store.treeRead("plan.json", parent: root, size: nil, mode: nil, limit: batch ? 4 << 20 : 65536)
        let marker = try JSONDecoder().decode(Marker.self, from: bytes)
        guard marker.format == 1, marker.requested == (try BottlePlan.requestedNames(requested)), !marker.generations.isEmpty, marker.generations.count <= BottlePlan.maximumResolvedPackages else { throw BottlePlan.invalid() }
        skipped = marker.skipped ?? [:]
        _ = try BottlePlan.survivingRequest(requested, skipped: skipped, batch: batch)
        var manifests: [String: Data] = [:]
        var remainingBytes = BottlePlan.maximumManifestBytes
        for (name, generation) in marker.generations.sorted(by: { $0.key < $1.key }) {
            guard BottlePlan.validName(name), PreparedGeneration.component(generation) else { throw BottlePlan.invalid() }
            let parent = try store.treeParent(["pkg", name, "unused"], root: root, create: false, protected: false); defer { close(parent) }
            let bytes = try store.treeRead(generation + ".json", parent: parent, size: nil, mode: nil, limit: min(remainingBytes, PreparedGeneration.maximumReceiptBytes))
            remainingBytes -= bytes.count
            let manifest = try PreparedGeneration.decode(bytes)
            guard manifest.installDirectory == nil, try manifest.directory == generation,
                  try manifest.descriptor().name == name else { throw BottlePlan.invalid() }
            try vendors.validate(manifest)
            manifests[name] = bytes
        }
        return manifests
    }
    private static func verifyRelocationTools() throws {
        let base = URL(fileURLWithPath: "/Library/Developer/CommandLineTools/usr")
        let tools = try InstallationStore(base: base, owner: 0, catalog: .current, verify: { _ in }, create: false)
        for (relative, identifier) in [("bin/install_name_tool", "com.apple.install_name_tool"),
                                       ("lib/libcodedirectory.dylib", "com.apple.libcodedirectory")] {
            let parts = relative.components(separatedBy: "/")
            let parent = try tools.treeParent(parts, root: tools.root, create: false, protected: true); defer { close(parent) }
            let fd = openat(parent, parts.last!, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { throw InstallError.message("Install Apple Command Line Tools before preparing bottles.") }; defer { close(fd) }
            var metadata = stat()
            guard fstat(fd, &metadata) == 0, metadata.st_uid == 0, metadata.st_mode & S_IFMT == S_IFREG,
                  metadata.st_mode & 0o022 == 0, InstallationStore.hasNoACL(fd) else { throw BottlePlan.invalid() }
            var code: SecStaticCode?, requirement: SecRequirement?
            let rule = "anchor apple and identifier \"\(identifier)\""
            guard SecStaticCodeCreateWithPath(base.appendingPathComponent(relative) as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess else {
                throw InstallError.message("Apple relocation tool signature is invalid.")
            }
        }
    }
    private static func verify(_ url: URL) throws {
        var code: SecStaticCode?, requirement: SecRequirement?, info: CFDictionary?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.preparer\""
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String: Any], let flags = values[kSecCodeInfoFlags as String] as? UInt32,
              flags & 0x10000 != 0, (values[kSecCodeInfoEntitlementsDict as String] as? [String: Any] ?? [:]).isEmpty else {
            throw InstallError.message("Preparation worker signature or runtime protection is invalid.")
        }
    }
}
