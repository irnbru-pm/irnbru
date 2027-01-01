import Foundation

/// One copy per menu helper. Concurrent cold starts wait for the same download.
public actor ReviewedCatalogCache {
    public static let shared = ReviewedCatalogCache(
        store: CatalogRevisionKeychain(),
        file: URL.cachesDirectory.appending(path: "dev.mxcl.irnbru.helper/pins.cms")
    )
    struct Download: Sendable {
        let catalog: ReviewedCatalog
        let etag: String?
        let revision: CatalogRevision

        init(catalog: ReviewedCatalog, etag: String?) {
            self.catalog = catalog
            self.etag = etag
            self.revision = CatalogRevision(catalog)
        }
    }

    typealias Fetch = @Sendable (Download?) async throws -> Download
    private let store: any CatalogRevisionStore
    private let file: URL?
    private let fetch: Fetch
    private var current: Download?
    private var pending: Task<Void, Never>?
    private var nextCheck = Date.distantPast
    private var backgroundError: Error?

    init(store: any CatalogRevisionStore, file: URL? = nil, fetch: @escaping Fetch = download) {
        self.store = store
        self.file = file
        self.fetch = fetch
    }

    public func maintain() async {
        while !Task.isCancelled {
            _ = try? await snapshot(background: true)
            do { try await Task.sleep(for: .seconds(max(1, nextCheck.timeIntervalSinceNow))) }
            catch { return }
        }
    }

    public func snapshot(background: Bool = false) async throws -> Data {
        try await snapshot(now: nil, background: background)
    }

    func snapshot(now clock: Date?, background: Bool = false) async throws -> Data {
        // Only automatic checks observe the failure backoff. A successful
        // refresh is shared by all callers until the next scheduled check.
        if (clock ?? Date()) >= nextCheck || (!background && backgroundError != nil) {
            if pending == nil {
                pending = Task { await refresh(now: clock) }
            }
            await pending?.value
        }
        // The download may have crossed the expiry boundary while we waited.
        let now = clock ?? Date()
        guard let current else { throw backgroundError ?? ReviewedCatalog.Failure.expired }
        try current.catalog.checkValidity(at: now)
        // A concurrent helper may have advanced the record during a failed
        // refresh or while this process was still serving its cached snapshot.
        guard try store.read() == current.revision else {
            backgroundError = ReviewedCatalog.Failure.rollback
            nextCheck = min(nextCheck, now.addingTimeInterval(300))
            throw ReviewedCatalog.Failure.rollback
        }
        return current.catalog.cms
    }

    private func refresh(now clock: Date?) async {
        defer { pending = nil }
        do {
            let value = try await fetch(current)
            let now = clock ?? Date()
            try value.catalog.checkValidity(at: now)
            let revision = value.revision
            try revision.check(against: current?.revision)
            let saved = try store.read()
            try revision.check(against: saved)
            if revision != saved { try store.replace(saved, with: revision) }
            if let file {
                // The file is disposable. Keychain remains authoritative even if
                // the cache is evicted or a write fails.
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? value.catalog.cms.write(to: file, options: .atomic)
            }
            current = value
            backgroundError = nil
            nextCheck = min(now.addingTimeInterval(.random(in: 19800...21600)),
                            Date(timeIntervalSince1970: Double(value.catalog.expires)))
        } catch {
            let now = clock ?? Date()
            backgroundError = error
            nextCheck = now.addingTimeInterval(300)
            if current == nil, let file, error is URLError || error is HTTPFailure {
                do { current = try restore(file, now: now) }
                catch { backgroundError = error }
            }
        }
    }

    private func restore(_ file: URL, now: Date) throws -> Download? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= ReviewedCatalog.limit,
              let cms = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: ReviewedCatalog.limit + 1),
              cms.count == info.st_size else { return nil }
        let value = Download(catalog: try ReviewedCatalog(cms, now: now), etag: nil)
        guard try store.read() == value.revision else { throw ReviewedCatalog.Failure.rollback }
        return value
    }

    struct HTTPFailure: LocalizedError {
        let url: URL
        let status: Int

        var errorDescription: String? {
            let host = url.host ?? url.absoluteString
            let reason = status == 404
                ? "The signed IrnBru package catalog was not found on \(host)"
                : "Could not download the signed IrnBru package catalog from \(host)"
            return "\(reason) (HTTP \(status)). IrnBru will retry automatically within 5 minutes."
        }
    }

    private static func download(_ old: Download?) async throws -> Download {
        let url = URL(string: "https://raw.githubusercontent.com/irnbru-pm/irnbru/main/Native/bru/preparation/core-post-install/pins.cms")!
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.setValue(old?.etag, forHTTPHeaderField: "If-None-Match")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.url == url else { throw URLError(.badServerResponse) }
        if http.statusCode == 304, let old, old.etag != nil {
            return Download(catalog: try ReviewedCatalog(old.catalog.cms), etag: old.etag)
        }
        guard http.statusCode == 200 else {
            throw HTTPFailure(url: url, status: http.statusCode)
        }
        guard http.expectedContentLength <= ReviewedCatalog.limit else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < ReviewedCatalog.limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return Download(catalog: try ReviewedCatalog(data), etag: http.value(forHTTPHeaderField: "ETag"))
    }
}
