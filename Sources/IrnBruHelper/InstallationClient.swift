import Foundation
import IrnBruCore
import IrnBruInstallation
import Synchronization

// Foundation's XPC connection supports sends/invalidation from arbitrary queues.
private struct InstallerPeer: @unchecked Sendable { let connection: NSXPCConnection }

final class InstallationClient: Sendable {

    func perform(_ operation: String, reviewed: Catalog? = nil, replacing: String = "", allowRunning: Bool = false, foreground: Bool = true, progress: @escaping @Sendable (String) -> Void = { _ in }, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            var window: PackageOperationWindow?
            do {
                let artifact = ToolArtifact(operation: operation)
                if foreground, let artifact {
                    window = try await MainActor.run {
                        let window = try PackageOperationWindow(name: artifact.name, action: "Install", cancel: {})
                        window.beginApprovedOperation()
                        return window
                    }
                }
                let progressWindow = window
                let payload: Data?
                if let artifact {
                    payload = try await ToolDownload.shared.fetch(artifact, reviewed: reviewed) { message in
                        progress(message)
                        Task { @MainActor in progressWindow?.progress(message) }
                    }
                } else { payload = nil }
                progress("Installing verified package…")
                await window?.progress("Installing verified package…")
                connect(operation, payload: payload, reviewed: reviewed, replacing: replacing, allowRunning: allowRunning) { result, failure in
                    if let warmup = Self.awsWarmup(operation: operation, result: result, failure: failure) {
                        DispatchQueue.global(qos: .utility).async { try? warmup.run() }
                    }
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

    // Let macOS assess the CLI's native libraries before first use. Publication
    // has already succeeded, so this best-effort launch never gates completion.
    static func awsWarmup(operation: String, result: String?, failure: String?) -> Process? {
        guard case .aws = ToolArtifact(operation: operation), result != nil, failure == nil,
              getuid() != 0, geteuid() != 0 else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/opt/bru/bin/aws")
        process.arguments = ["--version"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["HOME": "/var/empty", "PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    func state(tool: String = "gh", installedOnly: Bool = false) async throws -> InstallationState {
        guard tool != "jq" else { throw InstallError.message("Use the general bottle inventory for jq.") }
        let state: InstallationState = try await withCheckedThrowingContinuation { continuation in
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
            if tool == "keyring" { proxy.keyringInstallationState(reply: finish) } else if tool == "vercel" { proxy.vercelInstallationState(reply: finish) } else if tool == "firebase" { proxy.firebaseInstallationState(reply: finish) } else if tool == "hog" { proxy.hogInstallationState(reply: finish) } else if tool == "supabase" { proxy.supabaseInstallationState(reply: finish) } else if tool == "railway" { proxy.railwayInstallationState(reply: finish) } else if tool == "az" { proxy.azInstallationState(reply: finish) } else if tool == "doctl" { proxy.doctlInstallationState(reply: finish) } else if tool == "fly" { proxy.flyInstallationState(reply: finish) } else if tool == "cf" { proxy.cfInstallationState(reply: finish) } else if tool == "gcloud" { proxy.gcloudInstallationState(reply: finish) } else if tool == "aws" { proxy.awsInstallationState(reply: finish) } else { proxy.installationState(reply: finish) }
            Task { try? await Task.sleep(for: .seconds(10)); finish(nil, "Installer did not respond. Open Packages in IrnBru to enable or update the privileged helper.") }
        }
        guard let package = ManagedPackage(rawValue: tool) else { throw InstallError.message("Unknown tool.") }
        if installedOnly && state.installed == nil { return state }
        return try await ToolReleases.shared.resolve(state, for: package)
    }
    private func connect(_ operation: String, payload: Data?, reviewed: Catalog?, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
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
        if let artifact = ToolArtifact(operation: operation), let tool = artifact.isotope {
            guard let payload, let reviewed, let review = try? JSONEncoder().encode(reviewed) else { finish(nil, "Missing reviewed package."); return }
            proxy.publishBundle(payload, package: tool.rawValue, review: review, replacing: replacing, allowRunning: allowRunning, reply: finish)
        } else {
            switch operation {
            case "aws-install", "aws-update":
                guard let payload else { finish(nil, "Missing package."); return }
                proxy.publishAWS(payload, digest: AWSCatalog.artifactDigest, replacing: replacing, allowRunning: allowRunning, reply: finish)
            case "refresh-cli": proxy.refreshBundledCLI(reply: finish)
            case "status": proxy.status(reply: finish)
            case "install":
                guard let payload else { finish(nil, "Missing package."); return }
                proxy.installGH(payload, digest: Catalog.current.digest, reply: finish)
            case "update":
                guard let payload else { finish(nil, "Missing package."); return }
                proxy.updateGH(payload, digest: Catalog.current.digest, replacing: replacing, allowRunning: allowRunning, reply: finish)
            case "remove": proxy.removeGH(digest: Catalog.current.digest, reply: finish)
            default: finish(nil, "Unknown operation.")
            }
        }
        Task {
            try? await Task.sleep(for: .seconds(180))
            finish(nil, "Installer timed out. Refresh status before retrying; the operation may have completed.")
        }
    }
}
