import Foundation
import AV5Core
import AV5Installation
import Synchronization

// Foundation's XPC connection supports sends/invalidation from arbitrary queues.
private struct InstallerPeer: @unchecked Sendable { let connection: NSXPCConnection }

final class InstallationClient: Sendable {
    let artifactURL: URL
    init(appURL: URL) { artifactURL = appURL.appendingPathComponent("Contents/Resources/Isotopes/gh") }

    func perform(_ operation: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do {
                let payload: Data?
                if operation == "install" {
                    let data = try Data(contentsOf: artifactURL)
                    try Catalog.current.validate(data, requestedDigest: Catalog.current.digest)
                    try Catalog.verifySignature(at: artifactURL)
                    payload = data
                } else { payload = nil }
                connect(operation, payload: payload, reply: reply)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    private func connect(_ operation: String, payload: Data?, reply: @escaping @Sendable (String?, String?) -> Void) {
        let connection = NSXPCConnection(machServiceName: InstallationIdentity.service, options: .privileged)
        connection.setCodeSigningRequirement(InstallationIdentity.requirement)
        connection.remoteObjectInterface = NSXPCInterface(with: InstallationService.self)
        let peer = InstallerPeer(connection: connection)
        let completed = Mutex(false)
        let finish: @Sendable (String?, String?) -> Void = { result, error in
            let first = completed.withLock { value in
                guard !value else { return false }; value = true; return true
            }
            if first { reply(result, error); peer.connection.invalidate() }
        }
        connection.invalidationHandler = { finish(nil, "Installer unavailable. Enable it in the app and approve it in System Settings.") }
        connection.activate()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, error.localizedDescription) }) as? InstallationService else {
            finish(nil, "Installer unavailable."); return
        }
        switch operation {
        case "status": proxy.status(reply: finish)
        case "install":
            guard let payload else { finish(nil, "Missing package."); return }
            proxy.installGH(payload, digest: Catalog.current.digest, reply: finish)
        case "remove": proxy.removeGH(digest: Catalog.current.digest, reply: finish)
        default: finish(nil, "Unknown operation.")
        }
        Task {
            try? await Task.sleep(for: .seconds(30))
            finish(nil, "Installer timed out. Refresh status before retrying; the operation may have completed.")
        }
    }
}
