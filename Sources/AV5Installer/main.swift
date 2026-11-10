import Foundation
import AV5Core
import AV5Installation
import CProcessInfo

actor Installer {
    private var store: InstallationStore?
    func jqState() throws -> Data {
        if store == nil { store = try InstallationStore(catalog: .current) }
        return try JSONEncoder().encode(store!.jqState())
    }
    func installJQ(candidate: String) throws -> String {
        guard candidate == JQCatalog.digest else { throw InstallError.message("jq candidate changed.") }
        if store == nil { store = try InstallationStore(catalog: .current) }
        let resources = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Isotopes")
        let manifest = try resource(resources.appendingPathComponent("jq-manifest.json"), limit: 4 * 1024 * 1024)
        return try store!.installJQ(source: resources.appendingPathComponent("jq"), manifest: manifest, candidate: candidate)
    }
    func awsState() throws -> Data {
        if store == nil { store = try InstallationStore(catalog: .current) }
        let vendor = try store!.awsState()
        let installed = try vendor.installed.map { entry in
            Catalog(digest: AWSCatalog.combinedDigest(manifest: entry.digest, launcher: try store!.awsLauncherDigest()), version: entry.version, size: entry.size)
        }
        return try JSONEncoder().encode(InstallationState(installed: installed, candidate: Catalog(digest: AWSCatalog.artifactDigest, version: AWSCatalog.version, size: 0)))
    }
    func publishAWS(digest: String, replacing: String) throws -> String {
        guard digest == AWSCatalog.artifactDigest, replacing.isEmpty || Catalog.validDigest(replacing) else { throw InstallError.message("AWS package differs from reviewed catalog.") }
        if store == nil { store = try InstallationStore(catalog: .current) }
        return try store!.withAWSOperation {
        let resources = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Isotopes")
        let manifest = try resource(resources.appendingPathComponent("aws-manifest.json"), limit: 4 * 1024 * 1024)
        let launcher = try resource(resources.appendingPathComponent("AV5AWS"), limit: 128 * 1024 * 1024)
        guard launcher.count == AWSCatalog.launcherSize, TreeManifest.hash(launcher) == AWSCatalog.launcherDigest else { throw InstallError.message("AWS launcher differs from reviewed catalog.") }
        let state = try JSONDecoder().decode(InstallationState.self, from: awsState())
        guard (state.installed?.digest ?? "") == replacing else { throw InstallError.message("AWS installation changed; refresh before updating.") }
        let previous = try store!.awsState().installed
        if previous != nil {
            let running = av_process_running_under("/opt/irnbru/aws")
            guard running == 0 else { throw InstallError.message("AWS update deferred while tools are running or cannot be inspected.") }
        }
        let result: String
        if previous?.digest == AWSCatalog.manifestDigest { result = "Installed · \(AWSCatalog.version)" }
        else {
            result = try store!.publishAWS(source: resources.appendingPathComponent("aws"), manifest: manifest, replacing: previous?.digest) {
                let running = av_process_running_under("/opt/irnbru/aws")
                guard running >= 0 else { throw InstallError.message("Cannot inspect running AWS tools; update deferred.") }
                return running > 0
            }
        }
        try store!.installAWSLauncher(launcher)
        return result
        }
    }
    private func resource(_ url: URL, limit: Int) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw InstallError.message("Missing reviewed resource.") }; defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit else { throw InstallError.message("Invalid reviewed resource.") }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: limit + 1) ?? Data()
        guard data.count == info.st_size else { throw InstallError.message("Resource changed during read.") }
        return data
    }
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
                let running = av_process_running_under("/opt/irnbru/gh")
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
    func jqInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.jqState(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func installJQ(candidate: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.installJQ(candidate: candidate), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func awsInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.awsState(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func publishAWS(digest: String, replacing: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.publishAWS(digest: digest, replacing: replacing), nil) } catch { reply(nil, error.localizedDescription) } }
    }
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
