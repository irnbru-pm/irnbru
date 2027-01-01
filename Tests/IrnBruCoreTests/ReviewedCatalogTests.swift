import Foundation
import Testing
import Synchronization
@testable import IrnBruCore

private func fixture() throws -> (Data, Date) {
    let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Native/bru/preparation/core-post-install")
    let cms = try Data(contentsOf: directory.appendingPathComponent("pins.cms"))
    let catalog = try ReviewedCatalog(cms)
    let envelope = try #require(try JSONSerialization.jsonObject(with: catalog.payload) as? NSDictionary)
    let source = try Data(contentsOf: directory.appendingPathComponent("pins.json"))
    var pins = try #require(envelope["pins"] as? [String: Any])
    for (field, name) in [("caCertificates", "ca-certificates"), ("fontconfig", "fontconfig")] {
        guard let current = envelope[field] else { continue }
        let legacy = try Data(contentsOf: directory.appendingPathComponent("legacy-\(name).json"))
        #expect(pins[name] as? NSDictionary == (try JSONSerialization.jsonObject(with: legacy) as? NSDictionary))
        pins[name] = current
    }
    #expect(pins as NSDictionary == (try JSONSerialization.jsonObject(with: source) as? NSDictionary))
    return (cms, Date(timeIntervalSince1970: Double(catalog.issued)))
}

@Test func catalogRejectsModifiedUnsignedAndExpiredContent() throws {
    let (cms, issued) = try fixture()
    var changed = cms
    changed[try #require(changed.range(of: Data("ca-certificates".utf8))).lowerBound] ^= 1
    #expect(throws: ReviewedCatalog.Failure.signature) { try ReviewedCatalog(changed) }
    #expect(throws: ReviewedCatalog.Failure.signature) { try ReviewedCatalog(Data("{}".utf8)) }
    #expect(throws: ReviewedCatalog.Failure.expired) { try ReviewedCatalog(cms, now: issued.addingTimeInterval(32 * 86400)) }
}

@Test func catalogCoalescesColdStartsAndRetainsOnlyValidSnapshots() async throws {
    actor Calls {
        var count = 0
        func increment() -> Int { count += 1; return count }
    }
    let calls = Calls()
    let (cms, issued) = try fixture()
    let cache = ReviewedCatalogCache(store: TestRevisions()) { old in
        guard await calls.increment() == 1 else {
            #expect(old?.etag == "test")
            throw URLError(.notConnectedToInternet)
        }
        return .init(catalog: try ReviewedCatalog(cms), etag: "test")
    }
    async let first = cache.snapshot(now: issued)
    async let second = cache.snapshot(now: issued)
    let pair = try await (first, second)
    #expect(pair.0 == cms && pair.1 == cms)
    #expect(await calls.count == 1)
    #expect(try await cache.snapshot(now: issued.addingTimeInterval(22000)) == cms)
    #expect(await calls.count == 2)
    #expect(try await cache.snapshot(now: issued.addingTimeInterval(22001), background: true) == cms)
    #expect(await calls.count == 2)
    #expect(try await cache.snapshot(now: issued.addingTimeInterval(22002)) == cms)
    #expect(await calls.count == 3)
    await #expect(throws: ReviewedCatalog.Failure.expired) { try await cache.snapshot(now: issued.addingTimeInterval(32 * 86400)) }
}

@Test func catalogRetriesMissingPublicationOnDemand() async throws {
    actor Publication {
        var attempts = 0
        func fetch() throws -> ReviewedCatalogCache.Download {
            attempts += 1
            guard attempts > 1 else { throw ReviewedCatalogCache.HTTPFailure(url: URL(string: "https://example.org/pins.cms")!, status: 404) }
            return .init(catalog: try ReviewedCatalog(fixture().0), etag: nil)
        }
    }
    let publication = Publication()
    let cache = ReviewedCatalogCache(store: TestRevisions()) { _ in try await publication.fetch() }
    let now = Date()
    for time in [now, now.addingTimeInterval(60)] {
        do {
            _ = try await cache.snapshot(now: time, background: true)
            Issue.record("Missing catalog was accepted")
        } catch {
            #expect(error.localizedDescription.contains("HTTP 404"))
            #expect(error.localizedDescription.contains("package catalog was not found on example.org"))
            #expect(error.localizedDescription.contains("retry automatically within 5 minutes"))
        }
    }
    #expect(await publication.attempts == 1)
    #expect(try await cache.snapshot(now: now.addingTimeInterval(61)) == fixture().0)
    #expect(await publication.attempts == 2)
}

@Test func catalogRetriesEveryFailureOnDemand() async throws {
    actor Server {
        var attempts = 0
        func fetch() throws -> ReviewedCatalogCache.Download {
            attempts += 1
            switch attempts {
            case 1: throw URLError(.timedOut)
            case 2: throw ReviewedCatalogCache.HTTPFailure(url: URL(string: "https://example.org/pins.cms")!, status: 503)
            case 3: throw ReviewedCatalog.Failure.signature
            default: return .init(catalog: try ReviewedCatalog(fixture().0), etag: nil)
            }
        }
    }
    let server = Server()
    let cache = ReviewedCatalogCache(store: TestRevisions()) { _ in try await server.fetch() }
    let (cms, now) = try fixture()
    await #expect(throws: URLError.self) { try await cache.snapshot(now: now) }
    await #expect(throws: ReviewedCatalogCache.HTTPFailure.self) { try await cache.snapshot(now: now) }
    await #expect(throws: ReviewedCatalog.Failure.signature) { try await cache.snapshot(now: now) }
    #expect(try await cache.snapshot(now: now) == cms)
    #expect(try await cache.snapshot(now: now) == cms)
    #expect(await server.attempts == 4)
}

private final class TestRevisions: CatalogRevisionStore {
    let saved = Mutex<CatalogRevision?>(nil)
    let writable = Mutex(true)
    func read() -> CatalogRevision? { saved.withLock { $0 } }
    func replace(_ previous: CatalogRevision?, with revision: CatalogRevision) throws {
        guard writable.withLock({ $0 }) else { throw CocoaError(.fileWriteNoPermission) }
        try saved.withLock {
            guard $0 == previous else { throw ReviewedCatalog.Failure.rollback }
            $0 = revision
        }
    }
}

@Test func catalogRequiresDurableAcceptanceAndRejectsStaleCachedCopies() async throws {
    let (cms, now) = try fixture()
    let catalog = try ReviewedCatalog(cms)
    let revision = CatalogRevision(catalog)
    let store = TestRevisions()
    func restart() -> ReviewedCatalogCache {
        ReviewedCatalogCache(store: store) { _ in .init(catalog: catalog, etag: nil) }
    }
    let cache = restart()
    store.writable.withLock { $0 = false }
    await #expect(throws: CocoaError.self) { try await cache.snapshot(now: now) }
    #expect(store.read() == nil)
    store.writable.withLock { $0 = true }
    #expect(try await cache.snapshot(now: now) == cms)
    #expect(store.read() == revision)
    store.writable.withLock { $0 = false }
    #expect(try await restart().snapshot(now: now) == cms)
    let newer = try CatalogRevision(issued: revision.issued + 1, digest: revision.digest)
    store.saved.withLock { $0 = newer }
    await #expect(throws: ReviewedCatalog.Failure.rollback) { try await cache.snapshot(now: now) }
    await #expect(throws: ReviewedCatalog.Failure.rollback) { try await restart().snapshot(now: now) }
    #expect(store.read() == newer)
}

@Test func catalogRejectsConflictingPayloadAtSameIssueTime() async throws {
    let (cms, now) = try fixture()
    let catalog = try ReviewedCatalog(cms)
    let store = TestRevisions()
    let conflicting = try CatalogRevision(issued: catalog.issued, digest: Data(repeating: 0, count: 32))
    store.saved.withLock { $0 = conflicting }
    let cache = ReviewedCatalogCache(store: store) { _ in .init(catalog: catalog, etag: "different") }
    await #expect(throws: ReviewedCatalog.Failure.rollback) { try await cache.snapshot(now: now) }
    #expect(store.read() == conflicting)
    #expect(throws: (any Error).self) { try CatalogRevision(issued: catalog.issued, digest: Data()) }
}

@Test func offlineCatalogRequiresExactPreviouslyAcceptedRevision() async throws {
    let (cms, now) = try fixture()
    let catalog = try ReviewedCatalog(cms)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "pins.cms")
    let store = TestRevisions()
    func offline() -> ReviewedCatalogCache {
        ReviewedCatalogCache(store: store, file: file) { _ in throw URLError(.notConnectedToInternet) }
    }
    await #expect(throws: URLError.self) { try await offline().snapshot(now: now) }
    let online = ReviewedCatalogCache(store: store, file: file) { _ in .init(catalog: catalog, etag: nil) }
    #expect(try await online.snapshot(now: now) == cms)
    #expect(try Data(contentsOf: file) == cms)
    let expiry = Date(timeIntervalSince1970: Double(catalog.expires))
    let warm = offline()
    #expect(try await warm.snapshot(now: expiry.addingTimeInterval(-1)) == cms)
    await #expect(throws: ReviewedCatalog.Failure.expired) { try await warm.snapshot(now: expiry, background: true) }
    await #expect(throws: ReviewedCatalog.Failure.expired) { try await offline().snapshot(now: expiry) }
    await #expect(throws: ReviewedCatalog.Failure.expired) { try await online.snapshot(now: now.addingTimeInterval(-301)) }

    let saved = try #require(store.read())
    store.saved.withLock { $0 = nil }
    await #expect(throws: ReviewedCatalog.Failure.rollback) { try await offline().snapshot(now: now) }
    #expect(store.read() == nil)
    let newer = try CatalogRevision(issued: catalog.issued + 1, digest: saved.digest)
    store.saved.withLock { $0 = newer }
    await #expect(throws: ReviewedCatalog.Failure.rollback) { try await offline().snapshot(now: now) }
    store.saved.withLock { $0 = saved }

    try Data("broken".utf8).write(to: file)
    await #expect(throws: ReviewedCatalog.Failure.signature) { try await offline().snapshot(now: now) }
    try Data(count: ReviewedCatalog.limit + 1).write(to: file)
    await #expect(throws: URLError.self) { try await offline().snapshot(now: now) }
    try FileManager.default.removeItem(at: file)
    let target = directory.appending(path: "other")
    try cms.write(to: target)
    try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    await #expect(throws: URLError.self) { try await offline().snapshot(now: now) }
    #expect(store.read() == saved)
}

@Test func catalogRestoresDuringServerOutageAndRepairsEvictedFile() async throws {
    let (cms, now) = try fixture()
    let catalog = try ReviewedCatalog(cms)
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "pins.cms")
    let store = TestRevisions()
    let online = ReviewedCatalogCache(store: store, file: file) { _ in .init(catalog: catalog, etag: nil) }
    _ = try await online.snapshot(now: now)
    let outage = ReviewedCatalogCache(store: store, file: file) { _ in
        throw ReviewedCatalogCache.HTTPFailure(url: URL(string: "https://example.org/pins.cms")!, status: 503)
    }
    #expect(try await outage.snapshot(now: now) == cms)
    let invalid = ReviewedCatalogCache(store: store, file: file) { _ in throw ReviewedCatalog.Failure.signature }
    await #expect(throws: ReviewedCatalog.Failure.signature) { try await invalid.snapshot(now: now) }
    try FileManager.default.removeItem(at: file)
    _ = try await online.snapshot(now: now.addingTimeInterval(22000))
    #expect(try Data(contentsOf: file) == cms)
}
