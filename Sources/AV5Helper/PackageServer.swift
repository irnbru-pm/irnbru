import AppKit
import AV5Core
import AV5Installation
import AV5UI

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
        let session = Session(engine: server.engine, installation: server.installation, approvals: server.approvals, awsApprovals: server.awsApprovals, updates: server.updates, ssh: server.ssh, gpg: server.gpg, reviewPackageInstall: true, packageApprovalNotice: {
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? PackageProgress)?.humanApprovalRequired()
        }, packagePreparationNotice: {
            (peer.connection.remoteObjectProxyWithErrorHandler { _ in } as? PackageProgress)?.preparationStarted()
        })
        connection.exportedObject = session
        connection.invalidationHandler = { session.connected.withLock { $0 = false } }
        connection.activate()
        return true
    }
}

@MainActor enum PackageReview {
    private static var reviewing = false

    static func checkResponse(_ response: NSApplication.ModalResponse, isCurrent: Bool) throws {
        guard isCurrent else { throw InstallError.message("Installation requester disconnected or approval settings changed.") }
        if response == .alertSecondButtonReturn { throw InstallError.canceled }
        guard response == .alertFirstButtonReturn else { throw InstallError.message("Installation review interrupted.") }
    }

    static func present(_ alert: NSAlert, willPresent: @escaping @MainActor () -> Void,
                        isCurrent: @escaping @MainActor () -> Bool = { true }) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            // A nested modal loop inside a main-queue Task starves queued UI and scrolling work.
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard isCurrent() else { continuation.resume(returning: .abort); return }
                    NSApp.activate()
                    willPresent()
                    continuation.resume(returning: alert.runModal())
                }
            }
        }
    }

    static func confirmBottle(_ review: BottleReview, willPresent: @escaping @MainActor () -> Void = {}, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true; defer { reviewing = false }
        let alert = NSAlert()
        let action = review.removing == true ? "Uninstall" : (review.upgrading ? "Upgrade" : "Install")
        alert.messageText = "\(action) \(review.requested)?"
        alert.icon = NSImage(systemSymbolName: "shippingbox.fill", accessibilityDescription: "Package installation")
        alert.informativeText = "Homebrew core → /opt/bru\nProtected installation. No credential access is granted. Replaced versions are retained."
        if review.removing == true {
            alert.informativeText = "Remove public links from /opt/bru. Protected files remain on disk; credentials, policies and configuration are unchanged."
        }
        if review.resolved == true { alert.informativeText += " Downloads and preparation begin after approval." }
        let changedDependencies = review.previous.filter { old in
            old.name != review.requested && review.packages.contains { $0.name == old.name && (review.resolved == true ? $0.version != old.version : $0.generation != old.generation) }
        }
        if !changedDependencies.isEmpty {
            alert.informativeText += " This also updates \(changedDependencies.count) installed dependencies listed below."
        }
        let details = PackageReviewDetails(review: review)
        alert.accessoryView = details
        alert.addButton(withTitle: "\(action) \(review.requested)")
        alert.addButton(withTitle: "Cancel")
        // A modal run loop cannot rely on the caller's cooperative Task monitor.
        let monitor = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated {
                if !isCurrent() { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(monitor, forMode: .modalPanel)
        defer { monitor.invalidate(); alert.window.orderOut(nil) }
        let response = await present(alert, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
    static func confirmManagedUpgrade(tool: String, state: InstallationState, willPresent: @escaping @MainActor () -> Void, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true; defer { reviewing = false }
        let name = tool == "aws" ? "AWS CLI" : "GitHub CLI"
        let alert = NSAlert()
        alert.messageText = "Upgrade \(name)?"
        alert.informativeText = "\(state.installed?.version ?? "") → \(state.candidate.version)\nIrnBru reviewed catalog. No credential access is granted.\n\nCandidate: \(state.candidate.digest)"
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 480, height: 100))
        information.show(package: tool == "aws" ? "aws-cli" : tool)
        alert.accessoryView = information
        alert.addButton(withTitle: "Upgrade \(name)"); alert.addButton(withTitle: "Cancel")
        let monitor = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { if !isCurrent() { NSApp.abortModal() } }
        }
        RunLoop.main.add(monitor, forMode: .modalPanel)
        defer { monitor.invalidate(); alert.window.orderOut(nil) }
        let response = await present(alert, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
    static func confirm(_ package: ManagedPackage, willPresent: @escaping @MainActor () -> Void = {}) async throws {
        guard let candidate = package.candidate else { throw InstallError.message("Use the bottle installation review.") }
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true
        defer { reviewing = false }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(candidate.version)?"
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 480, height: 100))
        information.show(package: package.rawValue)
        alert.accessoryView = information
        alert.informativeText = "Requested by bru.\nSource: \(package.source)\nDestination: \(package.command)\n" + "Includes the credential-aware gh integration.\n" + "Installation grants no credential access.\n\nCandidate: \(candidate.digest)"
        alert.addButton(withTitle: "Install \(package.name)")
        alert.addButton(withTitle: "Cancel")
        try checkResponse(await present(alert, willPresent: willPresent), isCurrent: true)
    }
}
