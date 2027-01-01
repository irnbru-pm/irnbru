import Foundation

// Run once per process in a fresh Tart guest. No reset or delete operation.
@main enum CatalogRevisionProbe {
    static func main() async throws {
        var virtual: Int32 = 0
        var size = MemoryLayout.size(ofValue: virtual)
        guard sysctlbyname("kern.hv_vmm_present", &virtual, &size, nil, 0) == 0,
              virtual == 1, CommandLine.arguments.count == 4 else { exit(64) }
        let earlier = try ReviewedCatalog(Data(contentsOf: URL(filePath: CommandLine.arguments[2])))
        let later = try ReviewedCatalog(Data(contentsOf: URL(filePath: CommandLine.arguments[3])))
        guard earlier.issued < later.issued else { exit(65) }
        let store = CatalogRevisionKeychain()
        let mode = CommandLine.arguments[1]
        let candidate = mode == "first" || mode == "replay" ? earlier : later
        let file = URL(filePath: "cached.cms")
        let cache = ReviewedCatalogCache(store: store, file: file) { _ in .init(catalog: candidate, etag: nil) }
        let offline = ReviewedCatalogCache(store: store, file: file) { _ in throw URLError(.notConnectedToInternet) }
        switch mode {
        case "first", "advance", "repeat":
            if mode == "first", try store.read() != nil { exit(66) }
            let stale = ReviewedCatalogCache(store: store) { _ in .init(catalog: earlier, etag: nil) }
            if mode == "advance" { _ = try await stale.snapshot() }
            guard try await cache.snapshot() == candidate.cms else { exit(1) }
            if mode == "advance" {
                do { _ = try await stale.snapshot(); exit(1) }
                catch ReviewedCatalog.Failure.rollback {}
            }
        case "offline":
            guard try await offline.snapshot() == later.cms else { exit(1) }
        case "expiry":
            let expiry = Date(timeIntervalSince1970: Double(later.expires))
            guard try await offline.snapshot(now: expiry.addingTimeInterval(-1)) == later.cms else { exit(1) }
            do { _ = try await offline.snapshot(now: expiry, background: true); exit(1) }
            catch ReviewedCatalog.Failure.expired {}
        case "disconnected":
            // Optional run with the guest NIC disconnected, using the real downloader.
            let network = ReviewedCatalogCache(store: store, file: file)
            guard try await network.snapshot() == later.cms else { exit(1) }
        case "disk-replay":
            try earlier.cms.write(to: file)
            do { _ = try await offline.snapshot(); exit(1) }
            catch ReviewedCatalog.Failure.rollback {}
        case "disk-damage":
            try Data("invalid".utf8).write(to: file)
            do { _ = try await offline.snapshot(); exit(1) }
            catch ReviewedCatalog.Failure.signature {}
        case "replay":
            do { _ = try await cache.snapshot(); exit(1) }
            catch ReviewedCatalog.Failure.rollback {}
        case "stale-writer":
            // A concurrent writer read an old stamp before another process advanced it.
            do { try store.replace(CatalogRevision(earlier), with: CatalogRevision(earlier)); exit(1) }
            catch {}
        default: exit(64)
        }
        guard let saved = try store.read(), saved == CatalogRevision(mode == "first" ? earlier : later) else { exit(1) }
        print("Passed \(mode) in PID \(getpid()) at revision \(saved.issued)")
    }
}
