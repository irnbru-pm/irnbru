import Foundation

/// One copy per menu helper. Concurrent cold starts wait for the same download.
public actor ReviewedCatalogCache {
    public static let shared = ReviewedCatalogCache()
    struct Download: Sendable {
        let catalog: ReviewedCatalog
        let etag: String?
    }

    typealias Fetch = @Sendable (Download?) async throws -> Download
    private let fetch: Fetch
    private var current: Download?
    private var pending: Task<Void, Never>?
    private var nextCheck = Date.distantPast
    private var backgroundError: Error?

    init(fetch: @escaping Fetch = download) { self.fetch = fetch }

    public func maintain() async {
        while !Task.isCancelled {
            _ = try? await snapshot(now: Date(), background: true)
            do { try await Task.sleep(for: .seconds(max(1, nextCheck.timeIntervalSinceNow))) }
            catch { return }
        }
    }

    public func snapshot(background: Bool = false) async throws -> Data {
        try await snapshot(now: Date(), background: background)
    }

    func snapshot(now: Date, background: Bool = false) async throws -> Data {
        // Only automatic checks observe the failure backoff. A successful
        // refresh is shared by all callers until the next scheduled check.
        if now >= nextCheck || (!background && backgroundError != nil) {
            if pending == nil {
                pending = Task { await refresh(now: now) }
            }
            await pending?.value
        }
        guard let current, Double(current.catalog.expires) > now.timeIntervalSince1970 else {
            throw backgroundError ?? ReviewedCatalog.Failure.expired
        }
        return current.catalog.cms
    }

    private func refresh(now: Date) async {
        defer { pending = nil }
        do {
            let value = try await fetch(current)
            if let previous = current?.catalog,
               value.catalog.issued < previous.issued ||
               (value.catalog.issued == previous.issued && value.catalog.payload != previous.payload) {
                throw ReviewedCatalog.Failure.rollback
            }
            current = value
            backgroundError = nil
            nextCheck = min(now.addingTimeInterval(.random(in: 19800...21600)),
                            Date(timeIntervalSince1970: Double(value.catalog.expires)))
        } catch {
            backgroundError = error
            nextCheck = now.addingTimeInterval(300)
        }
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
