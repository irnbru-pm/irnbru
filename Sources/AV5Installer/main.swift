import Foundation
import AV5Core
import AV5Installation
import CProcessInfo
import Synchronization

final class InstallerConnection: Sendable {
    let id = UUID()
    let alive = Mutex(true)
    var connected: Bool { alive.withLock { $0 } }
}

actor Installer {
    private struct Pending {
        let worker: BottleWorker
        let plan: BottlePlan
        let review: BottleReview
        var approval: BottleApproval
    }
    private var pending: [UUID: Pending] = [:]
    private var preparing = false
    func disconnect(_ connection: InstallerConnection) { pending.removeValue(forKey: connection.id) }
    func prepareBottle(_ name: String, connection: InstallerConnection) async throws -> Data {
        guard BottlePlan.validName(name), !preparing, pending.isEmpty, connection.connected else {
            throw InstallError.message("Preparation is busy or the request is invalid.")
        }
        preparing = true; defer { preparing = false }
        let workerURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("bru-prepare")
        let worker = try BottleWorker(executable: workerURL, formula: name)
        defer { worker.stop() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(600))
        while try !worker.completed() {
            guard connection.connected, ContinuousClock.now < deadline else { throw InstallError.message("Preparation canceled or timed out.") }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard connection.connected else { throw InstallError.message("Installation requester disconnected.") }
        let plan = try worker.plan(requested: name)
        if store == nil { store = try InstallationStore(catalog: .current) }
        let review = try plan.review(job: worker.id, state: store!.bottleState(for: plan))
        pending[connection.id] = Pending(worker: worker, plan: plan, review: review,
            approval: BottleApproval(review: review, connection: connection.id))
        let jobID = worker.id
        Task { try? await Task.sleep(for: .seconds(300)); self.expire(connection.id, job: jobID) }
        return try JSONEncoder().encode(review)
    }
    private func expire(_ session: UUID, job: UUID) {
        if pending[session]?.review.job == job { pending.removeValue(forKey: session) }
    }
    func approveBottle(_ job: String, digest: String, connection: InstallerConnection) throws -> String {
        guard var value = pending.removeValue(forKey: connection.id) else {
            throw InstallError.message("No prepared installation belongs to this connection.")
        }
        try value.approval.consume(job: job, digest: digest, connection: connection.id, connected: connection.connected)
        guard let store else { throw InstallError.message("Installer unavailable.") }
        return try store.publishBottle(value.plan, source: value.worker.source, expectedState: value.review.state) { connection.connected }
    }

    func bottleInventory() throws -> Data {
        if store == nil { store = try InstallationStore(catalog: .current) }
        return try store!.bottleInventory()
    }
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
            let running = av_process_running_under("/opt/bru/aws")
            guard running == 0 else { throw InstallError.message("AWS update deferred while tools are running or cannot be inspected.") }
        }
        let result: String
        if previous?.digest == AWSCatalog.manifestDigest { result = "Installed · \(AWSCatalog.version)" }
        else {
            result = try store!.publishAWS(source: resources.appendingPathComponent("aws"), manifest: manifest, replacing: previous?.digest) {
                let running = av_process_running_under("/opt/bru/aws")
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
                let running = av_process_running_under("/opt/bru/gh")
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
    let connection = InstallerConnection()
    init(_ installer: Installer) { self.installer = installer }
    func prepareBottle(_ name: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareBottle(name, connection: connection), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func approveBottle(_ job: String, digest: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.approveBottle(job, digest: digest, connection: connection), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func bottleInventory(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bottleInventory(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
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
        let session = Session(installer)
        connection.exportedObject = session
        connection.invalidationHandler = {
            session.connection.alive.withLock { $0 = false }
            Task { await session.installer.disconnect(session.connection) }
        }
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
