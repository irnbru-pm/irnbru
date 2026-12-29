import AppKit
import Foundation
import IrnBruAuthorization
import IrnBruCore
import IrnBruInstallation
import ServiceManagement
import Synchronization

private struct LifecycleError: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

// Each instance owns a single authenticated request and any idle lock it leases.
@MainActor final class LifecycleConnection {
    private let connection: NSXPCConnection
    init(_ name: String) {
        connection = NSXPCConnection(machServiceName: name, options: .privileged)
        connection.setCodeSigningRequirement(InstallationIdentity.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: InstallerLifecycleService.self)
    }
    func close() { connection.invalidate() }

    static func trashHomebrew(_ inode: UInt64) async throws {
        let connection = LifecycleConnection(InstallationIdentity.lifecycle)
        defer { connection.close() }
        _ = try await connection.request(.trashHomebrew(inode))
    }

    func releaseIdle() async {
        await withCheckedContinuation { continuation in
            let completed = Mutex(false)
            let finish: @Sendable () -> Void = {
                if completed.withLock({ done in guard !done else { return false }; done = true; return true }) {
                    continuation.resume()
                }
            }
            guard let peer = connection.remoteObjectProxyWithErrorHandler({ @Sendable _ in finish() }) as? InstallerLifecycleService else {
                finish(); return
            }
            peer.releaseIdle(reply: finish)
        }
        close()
    }

    enum Request {
        case generation
        case waitForIdle(retiring: Bool)
        case refreshCLI(String)
        case trashHomebrew(UInt64)
    }

    func request(_ request: Request) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let completed = Mutex(false)
            let finish: @Sendable (Result<String, Error>) -> Void = { result in
                if completed.withLock({ done in guard !done else { return false }; done = true; return true }) {
                    continuation.resume(with: result)
                }
            }
            let disconnected: @Sendable () -> Void = { finish(.failure(LifecycleError("Installer connection closed."))) }
            connection.invalidationHandler = disconnected
            connection.interruptionHandler = disconnected
            connection.activate()
            guard let peer = connection.remoteObjectProxyWithErrorHandler({ @Sendable error in finish(.failure(error)) }) as? InstallerLifecycleService else {
                disconnected(); return
            }
            let reply: @Sendable (String?) -> Void = { error in
                if let error { finish(.failure(LifecycleError(error))) } else { finish(.success("")) }
            }
            switch request {
            case .waitForIdle(let retiring): peer.waitForIdle(retiring: retiring, reply: reply)
            case .refreshCLI(let expected): peer.refreshCLI(expectedGeneration: expected, reply: reply)
            case .trashHomebrew(let inode): peer.trashHomebrew(expectedInode: inode, reply: reply)
            case .generation:
                peer.generation { finish(.success($0)) }
                DispatchQueue.global().asyncAfter(deadline: .now() + 5) { finish(.failure(LifecycleError("Installer identity check timed out."))) }
            }
        }
    }
}

@MainActor enum InstallerUpdate {
    static var service: SMAppService { .daemon(plistName: InstallationIdentity.service + ".plist") }
    private(set) static var setupComplete = false
    private static var inFlight: Task<Bool, Error>?

    private(set) static var reloadingMenuHelper = false

    private static func reloadMenuHelper(after updateInstaller: () async throws -> Void = {}) async throws {
        // Older menu helpers send the app a quit request when launchd stops them.
        let agent = LaunchAgent(appURL: Bundle.main.bundleURL)
        let previous = NSRunningApplication.runningApplications(withBundleIdentifier: Identity.helper).filter {
            $0.executableURL?.standardizedFileURL == agent.helperURL.standardizedFileURL
        }
        func isRunning(_ app: NSRunningApplication) -> Bool {
            let pid = app.processIdentifier
            guard pid > 0 else { return false }
            // Launch Services can still report a helper that launchd has reaped.
            return kill(pid, 0) == 0 || errno != ESRCH
        }
        reloadingMenuHelper = true
        defer { reloadingMenuHelper = false }
        try await agent.stop()
        // Launch Services can also own a helper outside the engine launchd job.
        for helper in previous where isRunning(helper) { helper.terminate() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while previous.contains(where: isRunning) {
            guard ContinuousClock.now < deadline else { throw LifecycleError("The previous menu helper did not quit.") }
            try await Task.sleep(for: .milliseconds(100))
        }
        if FileManager.default.fileExists(atPath: agent.loginURL.path) { try agent.setLoginEnabled(true) }
        do {
            try await updateInstaller()
        } catch {
            try? await agent.start()
            throw error
        }
        try await agent.start()
    }

    static var menuHelperNeedsRestart: Bool {
        let url = LaunchAgent(appURL: Bundle.main.bundleURL).helperURL
        return NSRunningApplication.runningApplications(withBundleIdentifier: Identity.helper).contains {
            liveExecutableCodeIdentity(pid: $0.processIdentifier, executableURL: url) == nil
        }
    }

    @discardableResult
    static func ensureCurrent(enable: Bool = false, repair: Bool = false) async throws -> Bool {
        if let inFlight {
            let installerChanged = try await inFlight.value
            if !enable || setupComplete && service.status == .enabled { return installerChanged }
        }
        let task = Task { try await update(enable: enable, repair: repair) }
        inFlight = task
        defer { inFlight = nil }
        return try await task.value
    }

    // Return whether a running menu helper needs to refresh its package cache.
    private static func update(enable: Bool, repair: Bool) async throws -> Bool {
        setupComplete = false
        let service = self.service
        let restartMenu = menuHelperNeedsRestart
        let old = try await loaded(InstallationIdentity.predecessor)
        let loadedCurrent = try await loaded(InstallationIdentity.service)
        let registered = service.status == .enabled || loadedCurrent
        let pendingKey = "privilegedInstallerUpdateInProgress"
        let interrupted = UserDefaults.standard.bool(forKey: pendingKey)
        if !registered && !enable && !old && !interrupted {
            if restartMenu { try await reloadMenuHelper() }
            return false
        }
        if service.status == .requiresApproval {
            throw LifecycleError("Approve the privileged helper in System Settings → Login Items & Extensions.")
        }
        let plist = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LaunchDaemons/" + InstallationIdentity.service + ".plist")
        let config = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        guard let environment = config?["EnvironmentVariables"] as? [String: String],
              let expected = environment[InstallationIdentity.generationKey], expected.count == 64 else {
            throw LifecycleError("The app is missing its installer identity.")
        }
        let live = await generation()
        let current = live == expected
        let replace = old || registered && (!current || repair)
        let bridge = old || replace && (live == nil || service.status != .enabled)
        let maintenance = SMAppService.daemon(plistName: InstallationIdentity.maintenance + ".plist")
        var lease: LifecycleConnection?
        defer { lease?.close() }
        if bridge {
            // A previous update may have left a registered bridge running from a
            // replaced executable. Probe it before asking it to take any locks.
            if maintenance.status == .enabled, await generation(InstallationIdentity.maintenance) == nil {
                try await InstallerRegistration.refresh(maintenance)
            } else {
                try InstallerRegistration.registerIfNeeded(status: maintenance.status) { try maintenance.register() }
            }
            guard maintenance.status == .enabled else {
                throw LifecycleError("Approve IrnBru in System Settings → Login Items & Extensions to finish the helper update.")
            }
        }
        if replace { UserDefaults.standard.set(true, forKey: pendingKey) }
        if replace || restartMenu && current {
            let connection = LifecycleConnection(bridge ? InstallationIdentity.maintenance : InstallationIdentity.lifecycle)
            lease = connection
            _ = try await connection.request(.waitForIdle(retiring: bridge))
        }
        if old { try await LaunchAgent(appURL: Bundle.main.bundleURL).stopPredecessor() }

        func finishUpdate() async throws {
            if replace || !registered && (enable || interrupted) {
                try await InstallerRegistration.refresh(service)
            }
            if !current || replace {
                var verified = false
                for _ in 0..<5 {
                    if await generation() == expected { verified = true; break }
                    try await Task.sleep(for: .milliseconds(200))
                }
                guard verified else { throw LifecycleError("The replacement installer did not report the bundled identity. Check its approval in System Settings.") }
            }
            if !replace || bridge { await lease?.releaseIdle() }
            if (bridge || interrupted) && maintenance.status == .enabled { try await maintenance.unregister() }
            UserDefaults.standard.removeObject(forKey: pendingKey)
            let publisher = LifecycleConnection(InstallationIdentity.lifecycle)
            defer { publisher.close() }
            _ = try await publisher.request(.refreshCLI(expected))
        }

        // The menu helper loads its package cache as soon as it launches.
        if restartMenu { try await reloadMenuHelper(after: finishUpdate) }
        else { try await finishUpdate() }
        do { try LaunchAgent(appURL: Bundle.main.bundleURL).reconcileLogin(installerVerified: true) }
        catch { NSLog("Could not configure login startup: %@", error.localizedDescription) }
        setupComplete = true
        return !restartMenu && (!current || replace)
    }

    static func replaceApplication(_ replace: @MainActor () async throws -> Void) async throws {
        if let inFlight { _ = try await inFlight.value }
        var lease: LifecycleConnection?
        defer { lease?.close() }
        if try await loaded(InstallationIdentity.service) {
            let current = LifecycleConnection(InstallationIdentity.lifecycle)
            lease = current
            _ = try await current.request(.waitForIdle(retiring: false))
        }
        try await replace()
    }

    static func writeDoctorProbe() async {
        let status = service.status
        let live = await generation()
        let result: [String: Any] = [
            "registered": status == .enabled || status == .requiresApproval,
            "enabled": status == .enabled,
            "responding": live?.isEmpty == false,
            "files": InstallationStore.cliSetupChecks()
        ]
        if let data = try? JSONSerialization.data(withJSONObject: result) {
            FileHandle.standardOutput.write(data)
        }
    }

    private static func generation(_ name: String = InstallationIdentity.lifecycle) async -> String? {
        let connection = LifecycleConnection(name)
        defer { connection.close() }
        return try? await connection.request(.generation)
    }

    @concurrent private static func loaded(_ label: String) async throws -> Bool {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        task.arguments = ["print", "system/" + label]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        return task.terminationStatus == 0
    }
}
