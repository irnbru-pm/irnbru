import Foundation
import Testing
@testable import IrnBruHelper

private let inventoryKeys = ["inventory", "gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"]

@MainActor private func settle(_ cache: PackageSnapshotCache) async throws {
    for _ in 0..<200 {
        if !cache.snapshot.refreshing { return }
        try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("Package cache did not settle")
}

@Test @MainActor func packageCacheSharesResultsAndRetainsThemOnFailure() async throws {
    let cache = PackageSnapshotCache()
    var calls = 0
    var fail = false
    cache.start { key, background in
        #expect(background == !fail)
        calls += 1
        if fail { throw CocoaError(.fileReadUnknown) }
        await Task.yield()
        return Data(key.utf8)
    }
    cache.refresh(); cache.refresh()
    try await settle(cache)
    #expect(calls == inventoryKeys.count + 1)
    let original = cache.snapshot
    cache.refresh()
    #expect(!cache.snapshot.refreshing)
    #expect(calls == inventoryKeys.count + 1)
    fail = true
    cache.refresh(force: true)
    #expect(cache.snapshot.inventory == original.inventory)
    try await settle(cache)
    #expect(cache.snapshot.inventory == original.inventory)
    #expect(cache.snapshot.tools == original.tools)
    #expect(cache.snapshot.updates == original.updates)
    #expect(cache.snapshot.checkedAt == original.checkedAt)
    #expect(cache.snapshot.errors.count == inventoryKeys.count + 1)
}

@Test @MainActor func packageCacheDropsPreMutationResponsesAndRefreshesAgain() async throws {
    let cache = PackageSnapshotCache()
    var pending: CheckedContinuation<Data, Never>?
    var calls = 0
    cache.start { key, _ in
        calls += 1
        if calls == 1 { return await withCheckedContinuation { pending = $0 } }
        return Data("new-\(key)".utf8)
    }
    while pending == nil { await Task.yield() }
    cache.changed()
    pending?.resume(returning: Data("old inventory".utf8))
    try await settle(cache)
    #expect(cache.snapshot.inventory == Data("new-inventory".utf8))
    #expect(cache.snapshot.updates == Data("new-updates".utf8))
    #expect(calls == inventoryKeys.count + 2)
}

@Test @MainActor func packageCacheChecksInventoryBeforeUpdateExpiry() async throws {
    let cache = PackageSnapshotCache()
    var keys: [String] = []
    cache.start { key, _ in keys.append(key); return Data(key.utf8) }
    try await settle(cache)
    keys = []
    cache.refresh(now: Date().addingTimeInterval(61))
    try await settle(cache)
    #expect(keys == inventoryKeys)
}

@Test @MainActor func outdatedJoinsColdCheckAndRefreshesOnlyOnRequest() async throws {
    let cache = PackageSnapshotCache()
    var checks = 0
    cache.start { key, background in
        if key == "updates" {
            checks += 1
            #expect(background == (checks == 1))
        }
        return Data("\(checks)".utf8)
    }
    let cold = await cache.outdated(force: false)
    #expect(cold.updates == Data("1".utf8))
    let warm = await cache.outdated(force: false)
    #expect(warm.checkedAt == cold.checkedAt)
    #expect(checks == 1)
    let fresh = await cache.outdated(force: true)
    #expect(fresh.updates == Data("2".utf8))
    let reused = await cache.outdated(force: false)
    #expect(reused.updates == fresh.updates)
    #expect(checks == 2)
    cache.changed()
    let changed = await cache.outdated(force: false)
    #expect(changed.updates == Data("3".utf8))
}

@Test @MainActor func staleOutdatedReturnsBeforeBackgroundRefreshCompletes() async throws {
    let cache = PackageSnapshotCache()
    var checks = 0
    cache.start { key, _ in
        if key == "updates" { checks += 1 }
        return Data("\(checks)".utf8)
    }
    try await settle(cache)
    let stale = await cache.outdated(force: false, now: Date().addingTimeInterval(3601))
    #expect(stale.updates == Data("1".utf8))
    #expect(stale.refreshing)
    try await settle(cache)
    #expect(cache.snapshot.updates == Data("2".utf8))
}

@Test @MainActor func outdatedReportsFailedRefreshWithoutPassingOldResultsOffAsNew() async throws {
    let cache = PackageSnapshotCache()
    var fail = false
    cache.start { key, _ in
        if key == "updates" {
            if fail { throw URLError(.notConnectedToInternet) }
            return Data(#"{"packages":[]}"#.utf8)
        }
        return Data(#"{"installation":{"installed":null}}"#.utf8)
    }
    let cold = await cache.outdated(force: false)
    let query = try HomebrewUpdates.outdatedQuery(cold, force: false)
    #expect(query["cached_updates"] != nil)
    #expect(query["inventory"] == nil)
    #expect(query["notice"] == nil)
    #expect((query["managed"] as? [String: Any])?["gh"] != nil)
    fail = true
    let failed = await cache.outdated(force: true)
    #expect(throws: (any Error).self) { try HomebrewUpdates.outdatedQuery(failed, force: true) }
    let cached = try HomebrewUpdates.outdatedQuery(failed, force: false)
    #expect(cached["notice"] != nil)
    #expect(cached["refresh_error"] != nil)
    cache.changed()
    let empty = await cache.outdated(force: false)
    #expect(throws: (any Error).self) { try HomebrewUpdates.outdatedQuery(empty, force: false) }
}
