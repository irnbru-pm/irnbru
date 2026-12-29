import Foundation
import IrnBruCore
import IrnBruInstallation
import CProcessInfo
import Synchronization

final class InstallerConnection: Sendable {
    let id = UUID()
    var progress: @Sendable (String) -> Void { report }
    private let report: @Sendable (String) -> Void
    let uid: uid_t
    init(uid: uid_t, report: @escaping @Sendable (String) -> Void) { self.uid = uid; self.report = report }
    let alive = Mutex(true)
    var connected: Bool { alive.withLock { $0 } }
}

actor Installer {
    private struct Pending {
        let alreadyInstalled: [String]
        let skipRunning: Bool
        let worker: BottleWorker
        let plan: ResolvedBottlePlan
        let review: BottleReview
        var approval: BottleApproval
        var selectedHooks: Set<String> = []
    }
    private var pending: [UUID: Pending] = [:]
    private struct PreparedJob {
        var alreadyInstalled: [String] = []
        let worker: BottleWorker
        let plan: BottlePlan
        let inventory: Data
        let review: BottleReview
        var approval: BottleApproval
    }
    private var preparedJobs: [UUID: PreparedJob] = [:]
    private enum Removal {
        case uninstall(RemovalPlan)
        case cleanup(GenerationCleanup)
    }
    private struct PendingRemoval {
        let plan: Removal
        var approval: BottleApproval
    }
    private var removals: [UUID: PendingRemoval] = [:]
    private var preparing = false
    private var retirement: UUID?

    func drain(for id: UUID, connected: @Sendable () -> Bool) async throws {
        guard retirement == nil else { throw InstallError.message("An installer update is already in progress.") }
        retirement = id
        // Synchronous package work has already left this actor. Approved and
        // pending reviews can still finish or disconnect while new work waits.
        while preparing || !pending.isEmpty || !removals.isEmpty || !preparedJobs.isEmpty {
            guard connected() else { throw InstallError.message("Installer update canceled.") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func endDrain(for id: UUID) {
        if retirement == id { retirement = nil }
    }

    func disconnect(_ connection: InstallerConnection) { pending.removeValue(forKey: connection.id); removals.removeValue(forKey: connection.id); preparedJobs.removeValue(forKey: connection.id) }
    func prepareBottle(_ name: String, catalog: Data, connection: InstallerConnection, upgrading: Bool = false, batch: Bool = false, skipRunning: Bool = false) async throws -> Data {
        guard (1...ReviewedCatalog.limit).contains(catalog.count), !preparing, pending.isEmpty, removals.isEmpty, preparedJobs.isEmpty, connection.connected else {
            throw InstallError.message("Preparation is busy or the request is invalid.")
        }
        try setupStore()
        if !batch, !upgrading, let package = try PreparedPackage(wire: name) {
            return try await preparePackage(package, catalog: catalog, connection: connection)
        }
        let requested = try BottlePlan.requestedNames(name)
        let missing = upgrading ? requested : try store!.missingBottles(requested, keepingInstalledListed: false)
        if missing.isEmpty {
            guard try store!.missingBottles(requested, keepingInstalledListed: true).isEmpty else {
                throw InstallError.message("Installed packages changed; retry the installation.")
            }
            let review = BottleReview.alreadyInstalled(name)
            return try JSONEncoder().encode(review)
        }
        let name = missing.joined(separator: "\n")
        connection.progress("Checking installed packages…")
        if !batch { try store!.preflightBottles(missing, requireInstalled: upgrading ? Set(requested) : []) }
        preparing = true; defer { preparing = false }
        let workerURL = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("bru-prepare")
        connection.progress("Resolving packages and checking installation requirements…")
        try store!.ensurePreparationAccount()
        let inventory = try store!.bottleInventory(forApproval: true)
        let worker = try BottleWorker(executable: workerURL, formula: name, inventory: inventory, catalog: catalog, batch: batch)
        var retained = false
        defer { if !retained { worker.stop() } }
        let started = ContinuousClock.now
        var resolution: ResolvedBottlePlan?
        while resolution == nil {
            try InstallationPhase.resolution.check(started: started, connected: connection.connected)
            resolution = try worker.resolved()
            if resolution == nil {
                guard try !worker.completed() else { throw InstallError.message("Worker exited before resolving packages.") }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        let plan = resolution!
        connection.progress("Checking installed dependencies…")
        guard try store!.bottleInventory(forApproval: true) == inventory else {
            throw InstallError.message("Installed packages changed during resolution. Retry the command.")
        }
        let review = try plan.initialReview(requested: name, upgrading: upgrading, batch: batch,
                                            job: worker.id, inventory: inventory) {
            try store!.preflightBottles(plan.packageNames, requireInstalled: upgrading ? Set(requested) : [])
        }
        let value = Pending(alreadyInstalled: requested.filter { !missing.contains($0) }, skipRunning: skipRunning, worker: worker, plan: plan, review: review,
            approval: BottleApproval(review: review, connection: connection.id))
        pending[connection.id] = value
        retained = true
        return try JSONEncoder().encode(review)
    }
    private func preparePackage(_ package: PreparedPackage, catalog: Data, connection: InstallerConnection) async throws -> Data {
        guard let store else { throw InstallError.message("Installer unavailable.") }
        preparing = true; defer { preparing = false }
        try store.ensurePreparationAccount()
        let key = package.storeName
        let inventory = try store.bottleInventory(forApproval: true)
        let upgrading = try store.missingBottles([key], keepingInstalledListed: false).isEmpty
        let executable = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("bru-prepare")
        connection.progress("Preparing " + package.displayName + "…")
        let worker = try BottleWorker(executable: executable, formula: key, inventory: inventory, catalog: catalog, package: package)
        let started = ContinuousClock.now
        while try !worker.completed() {
            try InstallationPhase.preparedPackage.check(started: started, connected: connection.connected)
            try await Task.sleep(for: .milliseconds(100))
        }
        let plan = try worker.plan(requested: key, upgrading: upgrading)
        guard try store.bottleInventory(forApproval: true) == inventory else { throw InstallError.message("Installed packages changed during package preparation. Retry the command.") }
        try package.validate(plan)
        let review = try store.bottleReview(plan, job: worker.id)
        preparedJobs[connection.id] = PreparedJob(worker: worker, plan: plan, inventory: inventory, review: review,
            approval: BottleApproval(review: review, connection: connection.id))
        return try JSONEncoder().encode(review)
    }
    func prepareRemoval(_ names: String, cleanup: Bool, connection: InstallerConnection) throws -> Data {
        guard names.utf8.count <= 8192, !preparing, pending.isEmpty, removals.isEmpty, preparedJobs.isEmpty, connection.connected else {
            throw InstallError.message("Installer is busy or removal request is invalid.")
        }
        try setupStore()
        let plan: Removal
        let review: BottleReview
        if cleanup {
            let selection = try store!.cleanupPlan(names.isEmpty ? [] : names.components(separatedBy: "\n"))
            plan = .cleanup(selection)
            review = try selection.review(job: UUID())
        } else {
            let selection = try store!.removalPlan(names.components(separatedBy: "\n"))
            plan = .uninstall(selection)
            review = try selection.review(job: UUID())
        }
        if !review.current {
            removals[connection.id] = PendingRemoval(plan: plan, approval: BottleApproval(review: review, connection: connection.id))
        }
        return try JSONEncoder().encode(review)
    }
    func approveBottle(_ job: String, digest: String, hooks: String, connection: InstallerConnection) async throws -> BottleApprovalResult {
        guard hooks.utf8.count <= 4096 else { throw InstallError.message("Invalid post-install selection.") }
        let selected = Set(hooks.split(separator: "\n").map(String.init))
        let offered = pending[connection.id]?.review.postInstallHooks ?? [:]
        guard selected.isSubset(of: Set(offered.keys)) else { throw InstallError.message("Invalid post-install selection.") }
        if var jobState = preparedJobs.removeValue(forKey: connection.id) {
            try jobState.approval.consume(job: job, digest: digest, connection: connection.id, connected: connection.connected)
            guard let store else { throw InstallError.message("Installer unavailable.") }
            connection.progress("Rechecking installed packages…")
            guard try store.bottleInventory(forApproval: true) == jobState.inventory else { throw InstallError.message("Installed packages changed since approval. Retry the command.") }
            return try publish(jobState.plan, review: jobState.review, worker: jobState.worker,
                               keeping: jobState.alreadyInstalled, store: store, connection: connection)
        }
        if var removal = removals.removeValue(forKey: connection.id) {
            try removal.approval.consume(job: job, digest: digest, connection: connection.id, connected: connection.connected)
            guard let store else { throw InstallError.message("Installer unavailable.") }
            switch removal.plan {
            case .uninstall(let plan): return .completed(try store.uninstall(plan) { connection.connected })
            case .cleanup(let plan): return .completed(try store.clean(plan) { connection.connected })
            }
        }
        guard var value = pending.removeValue(forKey: connection.id) else {
            throw InstallError.message("No prepared installation belongs to this connection.")
        }
        try value.approval.consume(job: job, digest: digest, connection: connection.id, connected: connection.connected)
        guard let store else { throw InstallError.message("Installer unavailable.") }
        var paused = false
        preparing = true; defer { preparing = false; if !paused { value.worker.stop() } }
        guard TreeManifest.hash(try store.bottleInventory(forApproval: true)) == value.review.state else { throw InstallError.message("Installed packages changed; retry for a new review.") }
        connection.progress("Rechecking installation state…")
        try store.preflightBottles(value.plan.packageNames, requireInstalled: value.review.upgrading ? Set(try BottlePlan.requestedNames(value.review.requested)) : [])
        connection.progress("Downloading and preparing approved packages…")
        let hooks = value.review.downloadSize == nil ? selected : value.selectedHooks
        let prepared: BottlePlan, finalReview: BottleReview
        do {
            (prepared, finalReview) = try await stage(value, selectedHooks: hooks, connection: connection, store: store)
        } catch let request as DownloadSizeRequest {
            let review = try pause(value, for: request, selectedHooks: hooks, connection: connection)
            paused = true
            return .reviewDownload(review)
        }
        if finalReview.current {
            return .current(skipped: finalReview.skippedPackages ?? [:])
        }
        if finalReview.skippedPackages != nil || finalReview.formulaReviews != nil || value.review.downloadSize != nil || finalReview.running != nil || !finalReview.removedDestinations.isEmpty || value.review.postInstallHooks != nil || !prepared.commandPublicationNotices.isEmpty {
            let inventory = try store.bottleInventory(forApproval: true)
            guard TreeManifest.hash(inventory) == value.review.state else { throw InstallError.message("Installed packages changed during preparation.") }
            preparedJobs[connection.id] = PreparedJob(alreadyInstalled: value.alreadyInstalled, worker: value.worker, plan: prepared,
                inventory: inventory, review: finalReview, approval: BottleApproval(review: finalReview, connection: connection.id))
            return .reviewCommands(finalReview)
        }
        return try publish(prepared, review: finalReview, worker: value.worker,
                           keeping: value.alreadyInstalled, store: store, connection: connection)
    }

    private func pause(_ value: Pending, for request: DownloadSizeRequest, selectedHooks: Set<String>, connection: InstallerConnection) throws -> BottleReview {
        guard connection.connected else { throw InstallError.message("Requester disconnected before download approval.") }
        let review = try request.review(for: value.review)
        pending[connection.id] = Pending(alreadyInstalled: value.alreadyInstalled, skipRunning: value.skipRunning, worker: value.worker, plan: value.plan,
            review: review, approval: BottleApproval(review: review, connection: connection.id), selectedHooks: selectedHooks)
        return review
    }

    private func stage(_ value: Pending, selectedHooks: Set<String>, connection: InstallerConnection, store: InstallationStore) async throws -> (BottlePlan, BottleReview) {
        if let request = value.review.downloadSize { try value.worker.approveDownload(request) }
        else { try value.worker.beginPreparation(selectedHooks: selectedHooks) }
        let started = ContinuousClock.now
        var previousProgress: String?
        while try !value.worker.completed() {
            if let request = try value.worker.downloadRequest() { throw request }
            if let status = try? value.worker.progress(), status != previousProgress {
                previousProgress = status; connection.progress(status)
            }
            try InstallationPhase.approvedBottles.check(started: started, connected: connection.connected)
            try await Task.sleep(for: .milliseconds(100))
        }
        guard connection.connected, TreeManifest.hash(try store.bottleInventory(forApproval: true)) == value.review.state else { throw InstallError.message("Installed packages changed or requester disconnected.") }
        connection.progress("Verifying prepared packages against the pinned resolution…")
        let receipts = try value.worker.manifests(requested: value.review.requested)
        return try value.plan.preparedReview(requested: value.review.requested, upgrading: value.review.upgrading,
            batch: value.worker.batch, manifests: receipts, skipped: value.worker.skipped, hooks: selectedHooks, skipRunning: value.skipRunning) {
            try store.bottleReview($0, job: value.worker.id)
        }
    }

    private func publish(_ plan: BottlePlan, review: BottleReview, worker: BottleWorker,
                         keeping alreadyInstalled: [String], store: InstallationStore,
                         connection: InstallerConnection) throws -> BottleApprovalResult {
        connection.progress("Installing packages under /opt/bru…")
        let result: BottleApprovalResult
        do {
            result = .completed(try store.publishBottle(plan, source: worker.source, expectedState: review.state,
                runtimeOwner: connection.uid, allowedRunning: Set(review.running ?? []),
                batch: worker.batch, progress: connection.progress) { connection.connected })
        } catch let partial as PartialInstallation {
            result = .partial(partial)
        }
        guard !alreadyInstalled.isEmpty else { return result }
        // Already installed roots were omitted from the worker request. Confirm
        // them before reporting success, including after a partial activation.
        guard connection.connected, try store.missingBottles(alreadyInstalled, keepingInstalledListed: true).isEmpty else {
            throw InstallError.message("Previously installed packages changed or requester disconnected. Refresh Packages.")
        }
        if case .partial(var partial) = result {
            partial.succeeded += alreadyInstalled
            return .partial(partial)
        }
        return result
    }

    func keepPackageListed(_ name: String, connection: InstallerConnection) throws -> String {
        guard connection.connected else { throw InstallError.message("Requester disconnected.") }
        try setupStore()
        guard try store!.promoteInstalledBottle(name) != nil else { throw InstallError.message("Package is no longer installed.") }
        return "Keeping \(name) listed."
    }
    func bottleInventory() throws -> Data {
        try setupStore()
        return try store!.bottleInventory()
    }
    private var store: InstallationStore?
    private func setupStore() throws {
        guard retirement == nil else { throw InstallError.message("The privileged helper is updating. Retry in a moment.") }
        guard store == nil else { return }
        store = try InstallationStore(catalog: .current)
    }
    func jqState() throws -> Data {
        throw InstallError.message("Use the general bottle inventory for jq.")
    }
    func installJQ(candidate: String) throws -> String {
        throw InstallError.message("The legacy jq installer is disabled. Use bru install jq with the current app.")
    }

    func bundleState(_ package: SignedCLIPackage) throws -> Data {
        try setupStore()
        return try JSONEncoder().encode(store!.bundleState(package))
    }
    func publishBundle(_ archive: Data, package name: String, review: Data, replacing: String, allowRunning: Bool) throws -> String {
        guard review.count <= 4096, let tool = ManagedPackage(rawValue: name), tool.manifestURL != nil else { throw InstallError.message("Invalid signed CLI candidate.") }
        let candidate = try JSONDecoder().decode(Catalog.self, from: review)
        try tool.validate(candidate)
        try setupStore()
        if tool == .gh {
            let destination = try InstallationStore(catalog: candidate)
            if replacing.isEmpty { return try destination.install(archive, digest: candidate.digest) }
            return try destination.update(archive, digest: candidate.digest, replacing: replacing) { path in
                let running = av_process_running_under(path)
                guard running >= 0 else { throw InstallError.message("Cannot check running tools.") }
                return running > 0 && !allowRunning
            }
        }
        guard let package = SignedCLIPackage(rawValue: name) else { throw InstallError.message("Unknown package.") }
        return try store!.publishBundle(package, archive: archive, replacing: replacing.isEmpty ? nil : replacing, allowRunning: allowRunning, reviewed: candidate)
    }
    func awsState() throws -> Data {
        try setupStore()
        return try JSONEncoder().encode(store!.awsState())
    }
    func publishAWS(_ payload: Data, digest: String, replacing: String, allowRunning: Bool) throws -> String {
        guard digest == AWSCatalog.artifactDigest, replacing.isEmpty || Catalog.validDigest(replacing) else { throw InstallError.message("AWS package differs from reviewed catalog.") }
        try setupStore()
        let state = try store!.awsState()
        guard state.installed?.digest == (replacing.isEmpty ? nil : replacing) else { throw InstallError.message("AWS installation changed. Refresh before retrying.") }
        try AWSCatalog.validatePackage(payload)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("irnbru-aws-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let package = temporary.appendingPathComponent("AWSCLIV2.pkg")
        try payload.write(to: package)
        let expanded = temporary.appendingPathComponent("expanded")
        // The pinned package is authenticated before parsing; no vendor installer scripts run.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/pkgutil")
        process.arguments = ["--expand-full", package.path, expanded.path]
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw InstallError.message("Cannot extract the verified AWS CLI package. Retry installation.") }
        let manifest = try resource(isotopeResources.appendingPathComponent("aws-manifest.json"), limit: 4 * 1024 * 1024)
        let launcher = try bundledAWSLauncher()
        return try store!.publishAWS(source: expanded.appendingPathComponent("aws-cli.pkg/Payload/aws-cli"), manifest: manifest, launcher: launcher, replacing: replacing.isEmpty ? nil : replacing) { directory in
            let running = av_process_running_under(directory)
            guard running >= 0 else { throw InstallError.message("Cannot inspect running AWS tools; update deferred.") }
            return running > 0 && !allowRunning
        }
    }

    private var isotopeResources: URL {
        Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Isotopes")
    }

    private func bundledAWSLauncher() throws -> Data {
        try resource(isotopeResources.appendingPathComponent("IrnBruAWS"), limit: 128 * 1024 * 1024)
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
        try setupStore()
        return try JSONEncoder().encode(store!.state())
    }
    func perform(_ operation: String, data: Data? = nil, digest: String = "", replacing: String = "", allowRunning: Bool = false) throws -> String {
        guard operation != "remove" else {
            throw InstallError.message("This legacy removal endpoint is disabled. Use the reviewed uninstall or cleanup flow.")
        }
        if operation == "install" || operation == "update" {
            guard let data else { throw InstallError.message("Missing artifact.") }
            try Catalog.current.validate(data, requestedDigest: digest)
        }
        try setupStore()
        guard let store else { throw InstallError.message("Installer unavailable.") }
        switch operation {
        case "refresh-cli":
            try store.installBundledCLI()
            try store.refreshAWSLauncher(bundledAWSLauncher)
            return "bru is current."
        case "status": return try store.status()
        case "install":
            guard let data else { throw InstallError.message("Missing artifact.") }
            return try store.install(data, digest: digest)
        case "update":
            guard let data else { throw InstallError.message("Missing artifact.") }
            return try store.update(data, digest: digest, replacing: replacing) { directory in
                let running = av_process_running_under(directory)
                guard running >= 0 else { throw InstallError.message("Cannot check running tools; update deferred.") }
                return running > 0 && !allowRunning
            }
        case "remove": return try store.remove(digest: digest)
        default: throw InstallError.message("Unsupported installer operation.")
        }
    }
}

final class Session: NSObject, InstallationService, Sendable {
    let installer: Installer
    let connection: InstallerConnection
    init(_ installer: Installer, uid: uid_t, report: @escaping @Sendable (String) -> Void) {
        self.installer = installer; connection = InstallerConnection(uid: uid, report: report)
    }
    func prepareCleanup(_ names: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareRemoval(names, cleanup: true, connection: connection), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func prepareUninstall(_ names: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareRemoval(names, cleanup: false, connection: connection), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func prepareBottle(_ name: String, catalog: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareBottle(name, catalog: catalog, connection: connection), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func prepareBatch(_ name: String, catalog: Data, upgrading: Bool, skipRunning: Bool, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareBottle(name, catalog: catalog, connection: connection, upgrading: upgrading, batch: true, skipRunning: skipRunning), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func prepareBottleUpgrade(_ name: String, catalog: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.prepareBottle(name, catalog: catalog, connection: connection, upgrading: true), nil) }
            catch { reply(nil, error.localizedDescription) } }
    }
    func approveBottleStep(_ job: String, digest: String, hooks: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try JSONEncoder().encode(await installer.approveBottle(job, digest: digest, hooks: hooks, connection: connection)), nil) }
            catch let outcome as PartialInstallation {
                reply(try? JSONEncoder().encode(BottleApprovalResult.partial(outcome)), nil)
            } catch { reply(nil, error.localizedDescription) } }
    }
    func keepPackageListed(_ name: String, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.keepPackageListed(name, connection: connection), nil) }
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
    func gcloudInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.gcloud), nil) } catch { reply(nil, error.localizedDescription) } }
    }

    func cfInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.cf), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func azInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.az), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func doctlInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.doctl), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func vercelInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.vercel), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func firebaseInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.firebase), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func hogInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.hog), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func supabaseInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.supabase), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func keyringInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.keyring), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func railwayInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.railway), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func flyInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.bundleState(.fly), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func awsInstallationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task { do { reply(try await installer.awsState(), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func publishBundle(_ archive: Data, package: String, review: Data, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.publishBundle(archive, package: package, review: review, replacing: replacing, allowRunning: allowRunning), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func publishAWS(_ payload: Data, digest: String, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task { do { reply(try await installer.publishAWS(payload, digest: digest, replacing: replacing, allowRunning: allowRunning), nil) } catch { reply(nil, error.localizedDescription) } }
    }
    func installationState(reply: @escaping @Sendable (Data?, String?) -> Void) {
        Task {
            do { reply(try await installer.state(), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func updateGH(_ payload: Data, digest: String, replacing: String, allowRunning: Bool, reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("update", data: payload, digest: digest, replacing: replacing, allowRunning: allowRunning), nil) }
            catch { reply(nil, error.localizedDescription) }
        }
    }
    func refreshBundledCLI(reply: @escaping @Sendable (String?, String?) -> Void) {
        Task {
            do { reply(try await installer.perform("refresh-cli"), nil) }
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

// NSXPCConnection supports concurrent proxy sends; configuration is completed before activation.
private struct ProgressPeer: @unchecked Sendable { let connection: NSXPCConnection }

final class Delegate: NSObject, NSXPCListenerDelegate {
    let installer = Installer()
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard connection.effectiveUserIdentifier != 0 else { return false }
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        connection.exportedInterface = NSXPCInterface(with: InstallationService.self)
        connection.remoteObjectInterface = NSXPCInterface(with: InstallationProgress.self)
        let progressPeer = ProgressPeer(connection: connection)
        let session = Session(installer, uid: connection.effectiveUserIdentifier) { message in
            (progressPeer.connection.remoteObjectProxyWithErrorHandler { _ in } as? InstallationProgress)?.installationProgress(message)
        }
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
    fputs("IrnBruInstaller must run as a system LaunchDaemon.\n", stderr)
    exit(1)
}
let maintenance = CommandLine.arguments.dropFirst() == ["--retire-installer"]
let lifecycle = NSXPCListener(machServiceName: maintenance ? InstallationIdentity.maintenance : InstallationIdentity.lifecycle)
let delegate = Delegate()
let lifecycleDelegate = LifecycleDelegate(installer: maintenance ? nil : delegate.installer)
lifecycle.delegate = lifecycleDelegate
lifecycle.resume()
if maintenance { dispatchMain() }
let listener = NSXPCListener(machServiceName: InstallationIdentity.service)
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
