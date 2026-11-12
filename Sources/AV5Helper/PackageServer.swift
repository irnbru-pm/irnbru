import AppKit
import AV5Core
import AV5Installation

final class PackageServer: NSObject, NSXPCListenerDelegate {
    private let server: Server
    private let listener = NSXPCListener(machServiceName: PackageIdentity.service)
    init(server: Server) { self.server = server; super.init(); listener.delegate = self; listener.resume() }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier == getuid() else { return false }
        connection.setCodeSigningRequirement(PackageIdentity.requirement)
        connection.exportedInterface = NSXPCInterface(with: PackageService.self)
        let session = Session(engine: server.engine, installation: server.installation, approvals: server.approvals, awsApprovals: server.awsApprovals, updates: server.updates, ssh: server.ssh, gpg: server.gpg, reviewPackageInstall: true)
        connection.exportedObject = session
        connection.invalidationHandler = { session.connected.withLock { $0 = false } }
        connection.activate()
        return true
    }
}

@MainActor enum PackageReview {
    private static var reviewing = false
    static func confirmBottle(_ review: BottleReview, isCurrent: @escaping @MainActor () -> Bool) throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true; defer { reviewing = false }
        let alert = NSAlert()
        let action = review.upgrading ? "Upgrade" : "Install"
        alert.messageText = "\(action) \(review.requested)?"
        alert.informativeText = "Reviews \(review.packages.count) protected package generations from Homebrew core in /opt/bru. Replaced generations are retained. This does not grant credential access."
        let changedDependencies = review.previous.filter { old in
            old.name != review.requested && review.packages.contains { $0.name == old.name && $0.generation != old.generation }
        }
        if !changedDependencies.isEmpty {
            alert.informativeText += " This also updates \(changedDependencies.count) installed dependencies listed below."
        }
        if let notices = review.preparationNotices, !notices.isEmpty {
            alert.informativeText += "\n\n" + notices.joined(separator: "\n\n")
        }
        let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 260))
        text.isEditable = false; text.isSelectable = true
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.string = review.packages.map { package in
            let old = review.previous.first { $0.name == package.name }
            return "\(package.name) \(old.map { $0.version + " → " } ?? "")\(package.version)\nPrevious generation: \(old?.generation ?? "not installed")\nBottle SHA-256: \(package.bottleDigest)\nGeneration: \(package.generation)" }.joined(separator: "\n\n") + "\n\nPublic paths:\n" + review.destinations.joined(separator: "\n") + "\n\nRetired public links (payloads retained):\n" + review.removedDestinations.joined(separator: "\n") + "\n\nApproval: \(review.digest)"
        let scroll = NSScrollView(frame: text.frame); scroll.hasVerticalScroller = true; scroll.documentView = text
        text.isVerticallyResizable = true; text.textContainer?.widthTracksTextView = true
        alert.accessoryView = scroll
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
        NSApp.activate()
        guard isCurrent(), alert.runModal() == .alertFirstButtonReturn, isCurrent() else {
            throw InstallError.message("Installation canceled or requester disconnected.")
        }
    }
    static func confirm(_ package: ManagedPackage) throws {
        guard let candidate = package.candidate else { throw InstallError.message("Use the bottle installation review.") }
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true
        defer { reviewing = false }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(candidate.version)?"
        alert.informativeText = "Requested by bru.\nSource: \(package.source)\nDestination: \(package.command)\n" + "Includes the credential-aware gh integration.\n" + "Installation grants no credential access.\n\nCandidate: \(candidate.digest)"
        alert.addButton(withTitle: "Install \(package.name)")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { throw InstallError.message("Installation canceled.") }
    }
}
