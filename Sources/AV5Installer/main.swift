import Foundation
import AV5Core
import AV5Installation
import CProcessInfo

actor Installer {
    private var store: InstallationStore?
    func state() throws -> Data {
        if store == nil { store = try InstallationStore(catalog: .current) }
        return try JSONEncoder().encode(store!.state())
    }
    func perform(_ operation: String, data: Data? = nil, digest: String = "", replacing: String = "") throws -> String {
        guard operation != "remove" else {
            throw InstallError.message("Removal and generation cleanup remain disabled.")
        }
        if operation == "install" || operation == "update" {
            guard let data else { throw InstallError.message("Missing artifact.") }
            try Catalog.current.validate(data, requestedDigest: digest)
        }
        if store == nil { store = try InstallationStore(catalog: .current) }
        guard let store else { throw InstallError.message("Installer unavailable.") }
        switch operation {
        case "status": return try store.status()
        case "install":
            guard let data else { throw InstallError.message("Missing artifact.") }
            return try store.install(data, digest: digest)
        case "update":
            guard let data else { throw InstallError.message("Missing artifact.") }
            return try store.update(data, digest: digest, replacing: replacing) {
                let running = av_process_running_under("/opt/av/av5/gh")
                guard running >= 0 else { throw InstallError.message("Cannot check running tools; update deferred.") }
                return running > 0
            }
        case "remove": return try store.remove(digest: digest)
        default: throw InstallError.message("Unsupported installer operation.")
        }
    }
}

final class Session: NSObject, InstallationService, Sendable {
    let installer: Installer
    init(_ installer: Installer) { self.installer = installer }
    func installationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await installer.state(), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func updateGH(_ payload: Data, digest: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("update", data: payload, digest: digest, replacing: replacing), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func status(reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("status"), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func installGH(_ payload: Data, digest: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("install", data: payload, digest: digest), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func removeGH(digest: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("remove", digest: digest), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
}

final class Delegate: NSObject, NSXPCListenerDelegate {
    let installer = Installer()
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0 else { return false }
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        connection.exportedInterface = NSXPCInterface(with: InstallationService.self)
        connection.exportedObject = Session(installer)
        connection.activate()
        return true
    }
}

guard geteuid() == 0 else {
    fputs("AV5Installer must run as a system LaunchDaemon.\n", stderr)
    exit(1)
}
let delegate = Delegate()
let listener = NSXPCListener(machServiceName: InstallationIdentity.service)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
