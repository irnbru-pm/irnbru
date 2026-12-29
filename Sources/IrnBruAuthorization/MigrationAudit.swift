import Foundation
import Darwin

extension HomebrewCredentialMigration {
    /// Inspect only the SDK's local log tree. Never include log text in the report.
    static func googleLogAudit(directory: URL, redact: Bool) -> String? {
        let root = directory.appendingPathComponent("logs")
        let fm = FileManager.default
        let incomplete = "Some Google Cloud logs couldn’t be checked. Review ~/.config/gcloud/logs."
        var info = stat()
        guard lstat(root.path, &info) == 0 else { return errno == ENOENT ? nil : incomplete }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return incomplete }
        var skipped = false
        guard let files = fm.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, _ in
            skipped = true
            return true
        }) else { return incomplete }
        var remaining = 0
        var budget = 64 * 1024 * 1024
        for case let file as URL in files {
            if files.level > 2 { files.skipDescendants(); skipped = true; continue }
            if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != false {
                skipped = true
                continue
            }
            guard file.pathExtension == "log" else { continue }
            do {
                if try checkGoogleLog(file, redact: redact, budget: &budget) { remaining += 1 }
            } catch { skipped = true }
            if budget <= 0 { skipped = true; break }
        }
        var notes: [String] = []
        if remaining > 0 { notes.append("Possible Google tokens remain in \(remaining) Google Cloud log file(s).") }
        if skipped { notes.append(incomplete) }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    private static func checkGoogleLog(_ file: URL, redact: Bool, budget: inout Int) throws -> Bool {
        let failure = AuthorizationFailure("Cannot verify Google Cloud log.")
        let fd = open(file.path, (redact ? O_RDWR : O_RDONLY) | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw failure }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_uid == getuid(), info.st_mode & 0o022 == 0,
              info.st_size <= min(budget, 8 * 1024 * 1024),
              flock(fd, (redact ? LOCK_EX : LOCK_SH) | LOCK_NB) == 0 else { throw failure }
        budget -= Int(info.st_size)
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        func contents() throws -> Data {
            try handle.seek(toOffset: 0)
            let data = try handle.read(upToCount: Int(info.st_size) + 1) ?? Data()
            guard data.count == info.st_size else { throw failure }
            return data
        }
        let original = try contents()
        guard let text = String(data: original, encoding: .utf8) else { throw failure }
        let pattern = #/(?:ya29\.|1//)[A-Za-z0-9._~-]{20,}|eyJ[A-Za-z0-9_-]+\.eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/#
        let matches = text.matches(of: pattern)
        guard !matches.isEmpty else { return false }
        guard redact else { return true }
        guard try contents() == original else { throw failure }
        // Overwrite only the affected bytes. Preserve permissions, offsets and other log entries.
        for match in matches {
            let range = match.range
            let offset = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
            let length = text.utf8.distance(from: range.lowerBound, to: range.upperBound)
            try handle.seek(toOffset: UInt64(offset))
            try handle.write(contentsOf: Data(repeating: 42, count: length))
        }
        try handle.synchronize()
        return String(decoding: try contents(), as: UTF8.self).contains(pattern)
    }

    package static func auditAWSKeys() -> String? {
        do {
            for name in ["config", "credentials"] {
                let text = try AWSProfiles.read(NSHomeDirectory() + "/.aws/" + name)
                if text.range(of: #"(?im)^\h*aws_(secret_access_key|session_token|security_token)\h*=\h*\S"#, options: .regularExpression) != nil {
                    return "AWS credential fields remain in ~/.aws/\(name)."
                }
            }
            return nil
        } catch { return "Couldn’t verify cleanup of the AWS profile files." }
    }
}
