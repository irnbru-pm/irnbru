import Foundation
import Testing
@testable import IrnBruHelper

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
    cache.start { key in
        calls += 1
        if fail { throw CocoaError(.fileReadUnknown) }
        await Task.yield()
        return Data(key.utf8)
    }
    cache.refresh(); cache.refresh()
    try await settle(cache)
    #expect(calls == 9)
    let original = cache.snapshot
    cache.refresh()
    #expect(!cache.snapshot.refreshing)
    #expect(calls == 9)
    fail = true
    cache.refresh(force: true)
    #expect(cache.snapshot.inventory == original.inventory)
    try await settle(cache)
    #expect(cache.snapshot.inventory == original.inventory)
    #expect(cache.snapshot.tools == original.tools)
    #expect(cache.snapshot.updates == original.updates)
    #expect(cache.snapshot.checkedAt == original.checkedAt)
    #expect(cache.snapshot.errors.count == 9)
}

@Test @MainActor func packageCacheDropsPreMutationResponsesAndRefreshesAgain() async throws {
    let cache = PackageSnapshotCache()
    var pending: CheckedContinuation<Data, Never>?
    var calls = 0
    cache.start { key in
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
    #expect(calls == 10)
}

@Test @MainActor func packageCacheChecksInventoryBeforeUpdateExpiry() async throws {
    let cache = PackageSnapshotCache()
    var keys: [String] = []
    cache.start { key in keys.append(key); return Data(key.utf8) }
    try await settle(cache)
    keys = []
    cache.refresh(now: Date().addingTimeInterval(61))
    try await settle(cache)
    #expect(keys == ["inventory", "gh", "aws", "gcloud", "cf", "fly", "az", "doctl"])
}
