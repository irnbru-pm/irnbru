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
    static func confirm(_ package: ManagedPackage) throws {
        guard !reviewing else { throw InstallError.message("Another package review is open.") }
        reviewing = true
        defer { reviewing = false }
        let alert = NSAlert()
        alert.messageText = "Install \(package.name) \(package.candidate.version)?"
        alert.informativeText = "Requested by bru.\nSource: \(package.source)\nDestination: \(package.command)\n" + (package == .jq ? "Includes the reviewed oniguruma runtime.\n" : "Includes the credential-aware gh integration.\n") + "Installation grants no credential access.\n\nCandidate: \(package.candidate.digest)"
        alert.addButton(withTitle: "Install \(package.name)")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { throw InstallError.message("Installation canceled.") }
    }
}
