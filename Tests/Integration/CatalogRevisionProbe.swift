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
        let cache = ReviewedCatalogCache(store: store) { _ in .init(catalog: candidate, etag: nil) }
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
