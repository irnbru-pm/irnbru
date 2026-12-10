import AppKit
import IrnBruCore
import IrnBruInstallation
import IrnBruUI

final class PackageServer: NSObject, NSXPCListenerDelegate {
    private let server: Server
    private let listener = NSXPCListener(machServiceName: PackageIdentity.service)
    init(server: Server) { self.server = server; super.init(); listener.delegate = self; listener.resume() }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.setCodeSigningRequirement(PackageIdentity.requirement)
        connection.exportedInterface = NSXPCInterface(with: PackageService.self)
        connection.remoteObjectInterface = NSXPCInterface(with: PackageProgress.self)
        let peer = Peer(connection: connection)
        let session = Session(engine: server.engine, installation: server.installation, approvals: server.approvals, awsApprovals: server.awsApprovals, gcloudApprovals: server.gcloudApprovals, cfApprovals: server.cfApprovals, flyApprovals: server.flyApprovals, cloudGates: server.cloudGates, updates: server.updates, ssh: server.ssh, gpg: server.gpg, reviewPackageInstall: true, cliPackageRequest: true, packageApprovalNotice: {
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? PackageProgress)?.humanApprovalRequired()
        }, packagePreparationNotice: {
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? PackageProgress)?.preparationStarted()
        }, packageProgress: { message in
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? PackageProgress)?.installationProgress(message)
        })
        connection.exportedObject = session
        connection.interruptionHandler = { session.connected.withLock { $0 = false }; peer.connection.invalidate() }
        connection.invalidationHandler = { session.connected.withLock { $0 = false } }
        connection.activate()
        return true
    }
}

@MainActor enum PackageReview {
    static var reviewing = false

    static func positionApproval(_ window: NSWindow, within screen: NSRect? = NSScreen.main?.visibleFrame) {
        window.level = .floating
        window.hidesOnDeactivate = false
        guard let screen else { return }
        window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - window.frame.width - 16, y: screen.maxY - 4))
    }

    static func checkResponse(_ response: NSApplication.ModalResponse, isCurrent: Bool) throws {
        guard isCurrent else { throw InstallError.message("Installation requester disconnected or approval settings changed.") }
        if response == .alertSecondButtonReturn { throw InstallError.canceled }
        guard response == .alertFirstButtonReturn else { throw InstallError.message("Installation review interrupted.") }
    }

    static func present(_ alert: NSAlert, willPresent: @escaping @MainActor () -> Void,
                        isCurrent: @escaping @MainActor () -> Bool = { true }) async -> NSApplication.ModalResponse {
        let monitor = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if NSApp.modalWindow === alert.window, !isCurrent() { NSApp.abortModal() } }
        }
        RunLoop.main.add(monitor, forMode: .modalPanel)
        defer { monitor.invalidate(); alert.window.orderOut(nil) }
        return await withCheckedContinuation { continuation in
            // A nested modal loop inside a main-queue Task starves queued UI and scrolling work.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard isCurrent() else { continuation.resume(returning: .abort); return }
                    alert.layout()
                    let window = alert.window
                    let screen = NSScreen.main?.visibleFrame
                    positionApproval(window, within: screen)
                    // NSAlert centers itself when the modal loop starts.
                    RunLoop.main.perform(inModes: [.modalPanel]) {
                        MainActor.assumeIsolated {
                            if NSApp.modalWindow === window { positionApproval(window, within: screen) }
                        }
                    }
                    NSApp.activate()
                    willPresent()
                    ApprovalChime.play()
                    continuation.resume(returning: alert.runModal())
                }
            }
        }
    }

    static func confirmManagedUpgrade(tool: String, state: InstallationState, willPresent: @escaping @MainActor () -> Void, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true; defer { reviewing = false }
        let name = ManagedPackage(rawValue: tool)?.name ?? tool
        let alert = NSAlert()
        alert.messageText = "Upgrade \(name)?"
        alert.informativeText = "\(state.installed?.version ?? "") → \(state.candidate.version)\nIrnBru reviewed catalog. No credential access is granted.\n\nCandidate: \(state.candidate.digest)"
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 420, height: 100))
        information.show(package: tool == "aws" ? "awscli" : tool)
        alert.accessoryView = information
        alert.addButton(withTitle: "Upgrade \(name)"); alert.addButton(withTitle: "Cancel")
        let response = await present(alert, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
    static func confirm(_ package: ManagedPackage, willPresent: @escaping @MainActor () -> Void = {}, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard let candidate = package.candidate else { throw InstallError.message("Use the bottle installation review.") }
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true
        defer { reviewing = false }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(candidate.version)?"
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 420, height: 100))
        information.show(package: package == .aws ? "awscli" : package.rawValue)
        alert.accessoryView = information
        alert.informativeText = "Source: \(package.source)\nDestination: \(package.command)\n" + "Includes the credential-aware \(package.rawValue) integration.\n" + "Installation grants no credential access.\n\nCandidate: \(candidate.digest)"
        alert.addButton(withTitle: "Install \(package.name)")
        alert.addButton(withTitle: "Cancel")
        let response = await present(alert, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
}
