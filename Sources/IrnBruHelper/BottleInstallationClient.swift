import Foundation
import IrnBruCore
import IrnBruInstallation
import Synchronization

@MainActor final class BottleInstallationClient: NSObject, InstallationProgress {
    var onProgress: (@MainActor (String) -> Void)?
    nonisolated func installationProgress(_ message: String) {
        guard message.utf8.count <= 512 else { return }
        Task { @MainActor in self.onProgress?(message) }
    }
    private let connection: NSXPCConnection
    override init() {
        connection = NSXPCConnection(machServiceName: InstallationIdentity.service, options: .privileged)
        connection.setCodeSigningRequirement(InstallationIdentity.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: InstallationService.self)
        super.init()
        connection.exportedInterface = NSXPCInterface(with: InstallationProgress.self)
        connection.exportedObject = self
        connection.activate()
    }
    func close() { onProgress = nil; connection.invalidate(); connection.exportedObject = nil }
    func keepListed(_ name: String) async throws -> String {
        let data = try await request(mayPublish: true) { peer, reply in
            peer.keepPackageListed(name) { result, error in reply(result.map { Data($0.utf8) }, error) }
        }
        return String(decoding: data, as: UTF8.self)
    }
    func inventory() async throws -> Data { try await request { $0.bottleInventory(reply: $1) } }
    func prepare(_ name: String, upgrading: Bool = false, removing: Bool = false, cleaning: Bool = false, batch: Bool = false, skipRunning: Bool = false) async throws -> BottleReview {
        let catalog = removing || cleaning ? Data() : try await ReviewedCatalogCache.shared.snapshot()
        let data = try await request { peer, reply in
            if cleaning { peer.prepareCleanup(name, reply: reply) }
            else if removing { peer.prepareUninstall(name, reply: reply) }
            else if batch { peer.prepareBatch(name, catalog: catalog, upgrading: upgrading, skipRunning: skipRunning, reply: reply) }
            else if upgrading { peer.prepareBottleUpgrade(name, catalog: catalog, reply: reply) }
            else { peer.prepareBottle(name, catalog: catalog, reply: reply) }
        }
        guard data.count <= 128 * 1024 * 1024 else { throw InstallError.message("Oversized installation review.") }
        let review = try JSONDecoder().decode(BottleReview.self, from: data)
        guard (review.cleaning == true) == cleaning else { throw InstallError.message("Unexpected cleanup review.") }
        return review
    }
    func approve(_ review: BottleReview, hooks: [String] = []) async throws -> BottleApprovalResult {
        let data = try await request(mayPublish: true) { peer, reply in
            peer.approveBottleStep(review.job.uuidString, digest: review.digest, hooks: hooks.joined(separator: "\n"), reply: reply)
        }
        guard data.count <= 128 * 1024 * 1024 else { throw InstallError.message("Oversized installation review.") }
        return try JSONDecoder().decode(BottleApprovalResult.self, from: data)
    }
    private func request(mayPublish: Bool = false, _ send: (InstallationService, @escaping @Sendable (Data?, String?) -> Void) -> Void) async throws -> Data {
        let missingReply = mayPublish
            ? "The installer did not confirm completion. Changes may already be active. Refresh Packages before retrying."
            : "The installer did not return a result. Reopen IrnBru and refresh Packages before retrying."
        var timeout: Task<Void, Never>?
        defer { timeout?.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            let completed = Mutex(false)
            let finish: @Sendable (Result<Data, any Error>) -> Void = { result in
                guard completed.withLock({ done in if done { return false }; done = true; return true }) else { return }
                continuation.resume(with: result)
            }
            connection.invalidationHandler = { @Sendable in
                finish(.failure(InstallError.message(missingReply)))
            }
            guard let peer = connection.remoteObjectProxyWithErrorHandler({ @Sendable in
                finish(.failure(InstallError.message(mayPublish ? missingReply : "Cannot connect to the IrnBru installer. Open Packages in IrnBru to enable or update the privileged helper. " + $0.localizedDescription)))
            }) as? InstallationService else {
                finish(.failure(InstallError.message("Installer unavailable."))); return
            }
            send(peer) { data, error in
                if let error { finish(.failure(PackageRequestFailure(message: error))) }
                else if let data { finish(.success(data)) }
                else { finish(.failure(InstallError.message(missingReply))) }
            }
            timeout = Task {
                do { try await Task.sleep(for: InstallationPhase.replyTimeout) } catch { return }
                finish(.failure(InstallError.message("Installation request timed out. " + missingReply)))
            }
        }
    }
}
