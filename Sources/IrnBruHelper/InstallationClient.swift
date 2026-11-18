import Foundation
import IrnBruCore
import IrnBruInstallation
import Synchronization

// Foundation's XPC connection supports sends/invalidation from arbitrary queues.
private struct InstallerPeer: @unchecked Sendable { let connection: NSXPCConnection }

final class InstallationClient: Sendable {
    let artifactURL: URL
    init(appURL: URL) { artifactURL = appURL.appendingPathComponent("Contents/Resources/Isotopes/gh") }

    func perform(_ operation: String, replacing: String = "", reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do {
                let payload: Data?
                if operation == "install" || operation == "update" {
                    let data = try Data(contentsOf: artifactURL)
                    try Catalog.current.validate(data, requestedDigest: Catalog.current.digest)
                    try Catalog.verifySignature(at: artifactURL)
                    payload = data
                } else { payload = nil }
                connect(operation, payload: payload, replacing: replacing, reply: reply)
            } catch { reply(nil, error.localizedDescription) }
        }
    }

    func state(tool: String = "gh") async throws -> InstallationState {
        guard tool != "jq" else { throw InstallError.message("Use the general bottle inventory for jq.") }
        return try await withCheckedThrowingContinuation { continuation in
            let connection = NSXPCConnection(machServiceName: InstallationIdentity.service, options: .privileged)
            connection.setCodeSigningRequirement(InstallationIdentity.requirement)
            connection.remoteObjectInterface = NSXPCInterface(with: InstallationService.self)
            let peer = InstallerPeer(connection: connection), completed = Mutex(false)
            let finish: @Sendable (Data?, String?) -> Void = { data, failure in
                let first = completed.withLock { value in guard !value else { return false }; value = true; return true }
                guard first else { return }
                defer { peer.connection.invalidate() }
                do {
                    guard let data, data.count <= 8192 else { throw InstallError.message(failure ?? "Open Packages in IrnBru and use the Privileged Helper toolbar button.") }
                    let state = try JSONDecoder().decode(InstallationState.self, from: data)
                    guard tool == "aws" ? state.candidate.digest == AWSCatalog.artifactDigest : state.candidate == Catalog.current else { throw InstallError.message("Installer catalog differs from this app. Update the installer before continuing.") }
                    continuation.resume(returning: state)
                } catch { continuation.resume(throwing: error) }
            }
            connection.invalidationHandler = { finish(nil, "Open Packages in IrnBru and use the Privileged Helper toolbar button.") }
            connection.activate()
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, "Cannot connect to the IrnBru installer. Open Packages and use the Privileged Helper toolbar button. " + error.localizedDescription) }) as? InstallationService else { finish(nil, "Installer unavailable."); return }
            if tool == "aws" { proxy.awsInstallationState(reply: finish) } else { proxy.installationState(reply: finish) }
            Task { try? await Task.sleep(for: .seconds(10)); finish(nil, "Installer did not respond. Open Packages in IrnBru and use the Privileged Helper toolbar button.") }
        }
    }
    private func connect(_ operation: String, payload: Data?, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void) {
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
        connection.invalidationHandler = { finish(nil, "Installer unavailable. Open Packages in IrnBru, use the Privileged Helper toolbar button, and approve it in System Settings if requested.") }
        connection.activate()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, "Cannot connect to the IrnBru installer. Open Packages and use the Privileged Helper toolbar button. " + error.localizedDescription) }) as? InstallationService else {
            finish(nil, "Installer unavailable."); return
        }
        switch operation {
        case "aws-install", "aws-update": proxy.publishAWS(digest: AWSCatalog.artifactDigest, replacing: replacing, reply: finish)
        case "status": proxy.status(reply: finish)
        case "install":
            guard let payload else { finish(nil, "Missing package."); return }
            proxy.installGH(payload, digest: Catalog.current.digest, reply: finish)
        case "update":
            guard let payload else { finish(nil, "Missing package."); return }
            proxy.updateGH(payload, digest: Catalog.current.digest, replacing: replacing, reply: finish)
        case "remove": proxy.removeGH(digest: Catalog.current.digest, reply: finish)
        default: finish(nil, "Unknown operation.")
        }
        Task {
            try? await Task.sleep(for: .seconds(30))
            finish(nil, "Installer timed out. Refresh status before retrying; the operation may have completed.")
        }
    }
}
