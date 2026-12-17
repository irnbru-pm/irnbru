import AppKit
import IrnBruAuthorization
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
    private static var pendingTaps: [@MainActor () -> Void] = []
    static var reviewing = false {
        didSet {
            // Claim the slot synchronously before another request can overtake
            // the queue. Disconnected callers throw without opening a window.
            while !reviewing && !pendingTaps.isEmpty { pendingTaps.removeFirst()() }
        }
    }

    static func enqueueTap(_ open: @escaping @MainActor () throws -> PackageOperationWindow) async throws -> PackageOperationWindow {
        guard reviewing else { return try open() }
        return try await withCheckedThrowingContinuation { continuation in
            pendingTaps.append { continuation.resume(with: Result { try open() }) }
        }
    }

    static func positionApproval(_ window: NSWindow, within screen: NSRect? = NSScreen.main?.visibleFrame) {
        window.level = .floating
        window.hidesOnDeactivate = false
        guard let screen else { return }
        window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - window.frame.width - 16, y: screen.maxY - 4))
    }

    enum ReviewKind { case installation, service }

    static func checkResponse(_ response: NSApplication.ModalResponse, isCurrent: Bool, kind: ReviewKind = .installation) throws {
        let subject = kind == .service ? "Service" : "Installation"
        guard isCurrent else { throw InstallError.message("\(subject) requester disconnected or approval settings changed.") }
        if response == .alertSecondButtonReturn {
            if kind == .service { throw InstallError.message("Service change canceled.") }
            throw InstallError.canceled
        }
        guard response == .alertFirstButtonReturn else { throw InstallError.message("\(subject) review interrupted.") }
    }

    static func present(_ window: ApprovalConfirmation, authentication: ToolApprovals? = nil, willPresent: @escaping @MainActor () -> Void,
                        isCurrent: @escaping @MainActor () -> Bool = { true }) async throws -> NSApplication.ModalResponse {
        let cancelIfStale: @MainActor @Sendable () -> Void = {
            guard !isCurrent() else { return }
            if NSApp.modalWindow === window { NSApp.stopModal(withCode: .abort) }
            window.touchID.cancelAuthentication()
        }
        let monitor = Timer(timeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated(cancelIfStale)
        }
        RunLoop.main.add(monitor, forMode: .modalPanel)
        defer { monitor.invalidate(); window.orderOut(nil); window.touchID.end() }
        let response: NSApplication.ModalResponse = await withCheckedContinuation { continuation in
            let present: @MainActor @Sendable () -> Void = {
                guard isCurrent() else { continuation.resume(returning: .abort); return }
                let screen = NSScreen.main?.visibleFrame
                positionApproval(window, within: screen)
                // AppKit centers the panel when the modal loop starts.
                let reposition: @MainActor @Sendable () -> Void = {
                    guard NSApp.modalWindow === window else { return }
                    positionApproval(window, within: screen)
                    if let authentication, isCurrent() {
                        window.touchID.listen(authentication.makeTouchIDContext, beside: window.approveButton,
                                              action: window.actionTitle, required: authentication.requiresTouchID)
                    }
                }
                RunLoop.main.perform(inModes: [.modalPanel]) { MainActor.assumeIsolated(reposition) }
                NSApp.activate()
                willPresent()
                ApprovalChime.play(takesFocus: true)
                continuation.resume(returning: NSApp.runModal(for: window))
            }
            // A nested modal loop inside a main-queue Task starves queued UI and scrolling work.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated(present) }
        }
        if response == .alertFirstButtonReturn, let authentication {
            guard isCurrent() else { return .abort }
            RunLoop.main.add(monitor, forMode: .common)
            try await authentication.authenticate(in: window.touchID, action: window.actionTitle)
        }
        return response
    }

    static func confirmManagedUpgrade(tool: String, state: InstallationState, requester: ExecutionEvidence? = nil, authentication: ToolApprovals? = nil, willPresent: @escaping @MainActor () -> Void, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true; defer { reviewing = false }
        let name = ManagedPackage(rawValue: tool)?.name ?? tool
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 414, height: 32), compact: true)
        information.show(package: tool == "aws" ? "awscli" : tool)
        let window = ApprovalConfirmation(package: name, version: state.candidate.version,
            previous: state.installed?.version, size: state.candidate.size,
            verification: "IrnBru catalog · No credential access granted.", digest: state.candidate.digest,
            information: information, upgrade: true, requester: requester)
        let response = try await present(window, authentication: authentication, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
    static func confirm(_ package: ManagedPackage, requester: ExecutionEvidence?, authentication: ToolApprovals, willPresent: @escaping @MainActor () -> Void = {}, isCurrent: @escaping @MainActor () -> Bool) async throws {
        guard let candidate = package.candidate else { throw InstallError.message("Use the bottle installation review.") }
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true
        defer { reviewing = false }
        let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 414, height: 32), compact: true)
        information.show(package: package == .aws ? "awscli" : package.rawValue)
        let window = ApprovalConfirmation(package: package.name, version: candidate.version, size: candidate.size,
            verification: "\(package.source) → \(package.command)\nIncludes the \(package.rawValue) integration. Installation grants no credential access.", digest: candidate.digest,
            information: information, upgrade: false, requester: requester)
        let response = try await present(window, authentication: authentication, willPresent: willPresent, isCurrent: isCurrent)
        try checkResponse(response, isCurrent: isCurrent())
    }
}
