import Foundation
import IrnBruCore
import IrnBruInstallation
import Synchronization

// Foundation's XPC connection supports sends/invalidation from arbitrary queues.
private struct InstallerPeer: @unchecked Sendable { let connection: NSXPCConnection }

final class InstallationClient: Sendable {

    func perform(_ operation: String, replacing: String = "", foreground: Bool = true, progress: @escaping @Sendable (String) -> Void = { _ in }, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            var window: PackageOperationWindow?
            do {
                if foreground, ["install", "update", "aws-install", "aws-update"].contains(operation) {
                    window = try await MainActor.run {
                        let window = try PackageOperationWindow(name: operation.hasPrefix("aws-") ? "AWS CLI" : "GitHub CLI", action: "Install", cancel: {})
                        window.beginApprovedOperation()
                        return window
                    }
                }
                let progressWindow = window
                let payload: Data?
                if ["install", "update", "aws-install", "aws-update"].contains(operation) {
                    let aws = operation.hasPrefix("aws-")
                    payload = try await ToolDownload.shared.fetch(aws: aws) { message in
                        progress(message)
                        Task { @MainActor in progressWindow?.progress(message) }
                    }
                } else { payload = nil }
                progress("Installing verified package…")
                await window?.progress("Installing verified package…")
                connect(operation, payload: payload, replacing: replacing) { result, failure in
                    Task { @MainActor in
                        if let failure { progressWindow?.fail(failure) } else { progressWindow?.complete() }
                        reply(result, failure)
                    }
                }
            } catch {
                await window?.fail(error.localizedDescription)
                reply(nil, error.localizedDescription)
            }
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
                    guard let data, data.count <= 8192 else { throw InstallError.message(failure ?? "Open Packages in IrnBru to enable or update the privileged helper.") }
                    let state = try JSONDecoder().decode(InstallationState.self, from: data)
                    guard state.candidate == ManagedPackage(rawValue: tool)?.candidate || (tool == "aws" && state.candidate.digest == AWSCatalog.artifactDigest) else { throw InstallError.message("Installer catalog differs from this app. Update the installer before continuing.") }
                    continuation.resume(returning: state)
                } catch { continuation.resume(throwing: error) }
            }
            connection.invalidationHandler = { finish(nil, "Open Packages in IrnBru to enable or update the privileged helper.") }
            connection.activate()
            guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, "Cannot connect to the IrnBru installer. Open Packages in IrnBru to enable or update the privileged helper. " + error.localizedDescription) }) as? InstallationService else { finish(nil, "Installer unavailable."); return }
            if tool == "vercel" { proxy.vercelInstallationState(reply: finish) } else if tool == "firebase" { proxy.firebaseInstallationState(reply: finish) } else if tool == "supabase" { proxy.supabaseInstallationState(reply: finish) } else if tool == "railway" { proxy.railwayInstallationState(reply: finish) } else if tool == "az" { proxy.azInstallationState(reply: finish) } else if tool == "doctl" { proxy.doctlInstallationState(reply: finish) } else if tool == "fly" { proxy.flyInstallationState(reply: finish) } else if tool == "cf" { proxy.cfInstallationState(reply: finish) } else if tool == "gcloud" { proxy.gcloudInstallationState(reply: finish) } else if tool == "aws" { proxy.awsInstallationState(reply: finish) } else { proxy.installationState(reply: finish) }
            Task { try? await Task.sleep(for: .seconds(10)); finish(nil, "Installer did not respond. Open Packages in IrnBru to enable or update the privileged helper.") }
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
        connection.invalidationHandler = { finish(nil, "Installer unavailable. Open Packages in IrnBru, enable or update the privileged helper, and approve it in System Settings if requested.") }
        connection.activate()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ error in finish(nil, "Cannot connect to the IrnBru installer. Open Packages in IrnBru to enable or update the privileged helper. " + error.localizedDescription) }) as? InstallationService else {
            finish(nil, "Installer unavailable."); return
        }
        switch operation {
        case "az-install", "az-update":
            proxy.publishAz(SignedCLIPackage.az.catalog.digest, replacing: replacing, reply: finish)
        case "doctl-install", "doctl-update":
            proxy.publishDoctl(SignedCLIPackage.doctl.catalog.digest, replacing: replacing, reply: finish)
        case "vercel-install", "vercel-update":
            proxy.publishVercel(SignedCLIPackage.vercel.catalog.digest, replacing: replacing, reply: finish)
        case "firebase-install", "firebase-update":
            proxy.publishFirebase(SignedCLIPackage.firebase.catalog.digest, replacing: replacing, reply: finish)
        case "supabase-install", "supabase-update":
            proxy.publishSupabase(SignedCLIPackage.supabase.catalog.digest, replacing: replacing, reply: finish)
        case "railway-install", "railway-update":
            proxy.publishRailway(SignedCLIPackage.railway.catalog.digest, replacing: replacing, reply: finish)
        case "fly-install", "fly-update":
            proxy.publishFly(SignedCLIPackage.fly.catalog.digest, replacing: replacing, reply: finish)
        case "cf-install", "cf-update":
            proxy.publishCF(SignedCLIPackage.cf.catalog.digest, replacing: replacing, reply: finish)
        case "gcloud-install", "gcloud-update":
            proxy.publishGcloud(SignedCLIPackage.gcloud.catalog.digest, replacing: replacing, reply: finish)
        case "aws-install", "aws-update":
            guard let payload else { finish(nil, "Missing package."); return }
            proxy.publishAWS(payload, digest: AWSCatalog.artifactDigest, replacing: replacing, reply: finish)
        case "refresh-cli": proxy.refreshBundledCLI(reply: finish)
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
            try? await Task.sleep(for: .seconds(180))
            finish(nil, "Installer timed out. Refresh status before retrying; the operation may have completed.")
        }
    }
}
