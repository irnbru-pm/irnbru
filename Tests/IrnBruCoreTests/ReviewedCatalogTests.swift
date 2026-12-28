import Foundation
import Testing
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
    if let current = envelope["caCertificates"] {
        let legacy = try Data(contentsOf: directory.appendingPathComponent("legacy-ca-certificates.json"))
        #expect(pins["ca-certificates"] as? NSDictionary == (try JSONSerialization.jsonObject(with: legacy) as? NSDictionary))
        pins["ca-certificates"] = current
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
    let cache = ReviewedCatalogCache { old in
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
    await #expect(throws: URLError.self) { try await cache.snapshot(now: issued.addingTimeInterval(32 * 86400)) }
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
    let cache = ReviewedCatalogCache { _ in try await publication.fetch() }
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
    let cache = ReviewedCatalogCache { _ in try await server.fetch() }
    let (cms, now) = try fixture()
    await #expect(throws: URLError.self) { try await cache.snapshot(now: now) }
    await #expect(throws: ReviewedCatalogCache.HTTPFailure.self) { try await cache.snapshot(now: now) }
    await #expect(throws: ReviewedCatalog.Failure.signature) { try await cache.snapshot(now: now) }
    #expect(try await cache.snapshot(now: now) == cms)
    #expect(try await cache.snapshot(now: now) == cms)
    #expect(await server.attempts == 4)
}
