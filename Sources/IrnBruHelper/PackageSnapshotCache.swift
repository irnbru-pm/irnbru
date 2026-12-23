import Foundation
import IrnBruCore

@MainActor final class PackageSnapshotCache {
    static let shared = PackageSnapshotCache()
    private(set) var snapshot = PackageSnapshot()
    private var loader: ((String, Bool) async throws -> Data)?
    private var lastInventoryAttempt = Date.distantPast
    private var lastUpdateAttempt = Date.distantPast
    private var generation = UUID()
    private var refreshAgain = false
    private var timer: Timer?

    func start(loader: @escaping (String, Bool) async throws -> Data) {
        self.loader = loader
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }
    func changed() {
        generation = UUID()
        refresh(force: true)
    }
    func refresh(force: Bool = false, now: Date = Date()) {
        guard let loader else { return }
        if snapshot.refreshing {
            refreshAgain = refreshAgain || force
            return
        }
        let checkUpdates = force || now.timeIntervalSince(lastUpdateAttempt) >= (snapshot.checkedAt == nil || snapshot.errors["updates"] != nil ? 60 : 3600)
        guard force || checkUpdates || now.timeIntervalSince(lastInventoryAttempt) >= 60 else { return }
        lastInventoryAttempt = now
        if checkUpdates { lastUpdateAttempt = now }
        snapshot.refreshing = true
        let id = generation
        Task {
            for key in ["inventory", "gh", "aws", "gcloud", "cf", "fly", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "keyring"] + (checkUpdates ? ["updates"] : []) {
                guard generation == id else { break }
                do {
                    let data = try await loader(key, !force)
                    guard generation == id else { break }
                    guard data.count <= 2 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
                    switch key {
                    case "inventory": snapshot.inventory = data
                    case "updates": snapshot.updates = data; snapshot.checkedAt = Date()
                    default: snapshot.tools[key] = data
                    }
                    snapshot.errors[key] = nil
                } catch {
                    guard generation == id else { break }
                    snapshot.errors[key] = error.localizedDescription
                }
            }
            snapshot.refreshing = false
            if refreshAgain {
                refreshAgain = false
                refresh(force: true)
            }
        }
    }
}
