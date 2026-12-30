import Foundation
import IrnBruCore
import IrnBruInstallation
import Synchronization

final class LifecycleSession: NSObject, InstallerLifecycleService, Sendable {
    let connected = Mutex(true)
    private let released = DispatchSemaphore(value: 0)
    private let work = DispatchGroup()
    let installer: Installer?
    init(installer: Installer?) { self.installer = installer }

    func generation(reply: @escaping @Sendable (String) -> Void) {
        reply(ProcessInfo.processInfo.environment[InstallationIdentity.generationKey] ?? "")
    }

    func trashHomebrew(expectedInode: UInt64, reply: @escaping @Sendable (String?) -> Void) {
        guard installer != nil, let caller = NSXPCConnection.current() else {
            reply("The installer is unavailable.")
            return
        }
        do {
            try HomebrewTrash.move(for: caller.effectiveUserIdentifier, expectedInode: expectedInode)
            reply(nil)
        } catch { reply(error.localizedDescription) }
    }

    func refreshCLI(expectedGeneration: String, reply: @escaping @Sendable (String?) -> Void) {
        guard let installer, !expectedGeneration.isEmpty,
              expectedGeneration == ProcessInfo.processInfo.environment[InstallationIdentity.generationKey] else {
            reply("The installer changed before bru could be refreshed."); return
        }
        Task {
            do { _ = try await installer.refreshCLI(); reply(nil) }
            catch { reply(error.localizedDescription) }
        }
    }

    func waitForIdle(retiring: Bool, reply: @escaping @Sendable (String?) -> Void) {
        guard retiring == (installer == nil) else { reply("Wrong installer service for this lifecycle request."); return }
        work.enter()
        Task {
            let id = UUID()
            do {
                try await installer?.drain(for: id, connected: { self.connected.withLock { $0 } })
                try await holdLocks(retiring: retiring, reply: reply)
            } catch { reply(error.localizedDescription) }
            await installer?.endDrain(for: id)
            work.leave()
        }
    }

    // Blocking on a kernel lock or the lease release must not occupy a Swift
    // cooperative executor thread, including the actor servicing package jobs.
    private func holdLocks(retiring: Bool, reply: @escaping @Sendable (String?) -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async { [self] in
                do {
                    try InstallationStore.whenPackageWorkFinishes(connected: { self.connected.withLock { $0 } }) {
                        for label in retiring ? [InstallationIdentity.predecessor, InstallationIdentity.service] : [] {
                            let target = "system/" + label
                            if try Self.launchctl(["print", target]) == 0 {
                                guard try Self.launchctl(["bootout", target]) == 0 else {
                                    throw InstallError.message("Could not stop \(label).")
                                }
                            }
                        }
                        reply(nil)
                        // Keep both locks until the app closes this connection. It can
                        // now restart an outdated menu helper without canceling a job.
                        self.released.wait()
                    }
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
    }

    func disconnect() {
        connected.withLock { $0 = false }
        released.signal()
    }

    func releaseIdle(reply: @escaping @Sendable () -> Void) {
        disconnect()
        work.notify(queue: .global(qos: .utility), execute: reply)
    }

    private static func launchctl(_ arguments: [String]) throws -> Int32 {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = arguments
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus
    }
}

final class LifecycleDelegate: NSObject, NSXPCListenerDelegate {
    let installer: Installer?
    init(installer: Installer?) { self.installer = installer }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0 else { return false }
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.app))
        let session = LifecycleSession(installer: installer)
        connection.exportedInterface = NSXPCInterface(with: InstallerLifecycleService.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.disconnect() }
        connection.activate()
        return true
    }
}
