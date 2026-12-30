import AppKit
import CryptoKit
import Security
@preconcurrency import XPC
import IrnBruAuthorization
import IrnBruInstallation
import IrnBruUI
import CProcessInfo

private final class ScriptPeer: @unchecked Sendable {
    let connection: xpc_connection_t
    let execution: ProcessExecution
    let cancellation = RequestCancellation()
    // All mutable peer state belongs to the main queue.
    var busy = false
    var prepared: (ScriptBlessing, [String], ExecutionEvidence, UUID)?
    var registered = false
    init(_ connection: xpc_connection_t) throws {
        self.connection = connection; execution = try ProcessExecution.capture(xpc_connection_get_pid(connection))
        guard execution.uid == getuid(), xpc_connection_get_euid(connection) == getuid() else { throw AuthorizationFailure("Wrong user session.") }
    }
}

@MainActor final class BlessingService {
    static let shared = BlessingService()
    private let store = VaultStore(service: "dev.mxcl.irnbru.blessings")
    private var authentication: ToolApprovals?
    private var listener: xpc_connection_t?
    private var stopped = true
    private var reviews: [UUID: () -> Void] = [:]
    private enum ReviewDecision {
        case denied, allowed
        case trust(LauncherIntermediary)
        case automatic(window: UUID?)
        case timed(ToolApprovals.ReviewWindow)

        var isAutomatic: Bool {
            if case .automatic = self { return true }
            return false
        }

        @MainActor func record(using authentication: ToolApprovals) {
            if case let .timed(ticket) = self { authentication.openReview(ticket) }
            if case let .automatic(window?) = self { authentication.renewReview(window) }
            ApprovalCounts.shared.record(isAutomatic ? .automaticApproval : .manualApproval)
        }
        case endorse(VerifiedLauncher, LauncherRuntimeRequirement)
    }
    var openConfiguration: (String) -> Void = { _ in }
    private struct Execution {
        let blessing: ScriptBlessing
        let evidence: ExecutionEvidence
        let interpreter: ProcessExecution
        let cancellation: RequestCancellation
    }
    var runningScriptNames: [String] {
        executions.values.map { "Blessed Script gate · " + URL(fileURLWithPath: $0.blessing.path).lastPathComponent }
    }
    private var executions: [ProcessExecution: Execution] = [:]
    private let runnerRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.bru\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"

    func start(authentication: ToolApprovals) throws {
        self.authentication = authentication; stopped = false
        let listener = xpc_connection_create_mach_service("dev.mxcl.irnbru.scripts", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        guard xpc_connection_set_peer_code_signing_requirement(listener, runnerRequirement) == 0 else { throw AuthorizationFailure("Cannot verify script clients.") }
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [weak self] event in MainActor.assumeIsolated { self?.accept(event) } }
        xpc_connection_activate(listener)
    }
    func stop() {
        stopped = true; reviews.values.forEach { $0() }; executions.removeAll()
        if let listener { xpc_connection_cancel(listener) }
    }
    private func account(_ path: String) -> String { SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func load(_ path: String, requireValid: Bool = true) throws -> ScriptBlessing? {
        guard let data = try store.read(account(path)) else { return nil }
        var value = try PropertyListDecoder().decode(ScriptBlessing.self, from: data)
        guard value.path == path, !requireValid || value.hasValidDeclaration else { throw AuthorizationFailure("Invalid Blessing record.") }
        let old = value
        try value.upgradeLauncherKeys(in: LauncherSettings.load())
        if value != old { try store.write(encode(value), account: account(path)) }
        return value
    }
    func snapshot() async throws -> Data {
        guard !stopped else { throw AuthorizationFailure("Script service unavailable.") }
        let data = try await Self.snapshot(from: store)
        guard !stopped else { throw AuthorizationFailure("Script service unavailable.") }
        return data
    }
    @concurrent nonisolated private static func snapshot(from store: VaultStore) async throws -> Data {
        let names = try store.names()
        guard names.count <= 1024 else { throw AuthorizationFailure("Too many Blessings to display.") }
        let settings = try LauncherSettings.load()
        let records = try names.compactMap { name -> ScriptBlessingSummary? in
            guard let data = try store.read(name) else { return nil }
            var blessing = try PropertyListDecoder().decode(ScriptBlessing.self, from: data)
            blessing.upgradeLauncherKeys(in: settings)
            let status: ScriptBlessingSummary.FileStatus
            if let contents = try? readBlessedScript(path: blessing.path) {
                status = contents == blessing.contents && blessing.hasValidDeclaration ? .reviewed : .changed
            } else {
                status = .unavailable
            }
            return ScriptBlessingSummary(blessing, fileStatus: status)
        }.sorted { $0.path < $1.path }
        return try JSONEncoder().encode(records)
    }
    func revoke(path: String, revision: UUID, verification: ExecutionEvidence.Verification, caller: CallerReview, validateRequester: @escaping () throws -> Void) async throws {
        let evidence = verification.evidence
        guard let authentication, let old = try load(path, requireValid: false), old.revision == revision, reviews.count < 8 else { throw AuthorizationFailure("Blessing changed or is unavailable.") }
        defer { caller.finish() }
        let authRevision = authentication.currentRevision
        let check = { [self] in
            try evidence.validateProcess()
            try validateRequester()
            guard !stopped, authentication.currentRevision == authRevision, try load(path, requireValid: false)?.revision == revision else { throw AuthorizationFailure("Blessing changed during revocation.") }
        }
        let decision = try await review(title: "Revoke Blessed Script?", details: "Revokes this Blessing and all its Launcher Endorsements.", blessing: old, evidence: evidence, confirm: "Revoke Blessed Script", revision: revision, caller: caller, validate: check)
        try await verification.revalidate()
        try check()
        try caller.accept()
        try store.delete(account(path))
        decision.record(using: authentication)
    }
    func updateEndorsement(path: String, revision: UUID, launcher: String, name: String, runtime: LauncherRuntimeRequirement?,
                 verification: ExecutionEvidence.Verification, caller: CallerReview,
                 validateRequester: @escaping () throws -> Void) async throws {
        let evidence = verification.evidence
        guard let authentication, let old = try load(path), old.revision == revision, reviews.count < 8 else {
            throw AuthorizationFailure("Blessing changed or is unavailable.")
        }
        defer { caller.finish() }
        let authRevision = authentication.currentRevision
        let check = { [self] in
            try evidence.validateProcess()
            try validateRequester()
            guard authentication.currentRevision == authRevision else {
                throw AuthorizationFailure("Authentication settings changed during script review.")
            }
            guard !stopped, try load(path)?.revision == revision else { throw AuthorizationFailure("Blessing changed or was revoked.") }
            if runtime != nil { try old.validateFile() }
        }
        try check()
        let updated: ScriptBlessing
        let details: String
        if let runtime {
            updated = try old.endorsing(launcher, runtime: runtime)
            details = "Allow \(name) to run this exact script automatically.\n\(launcher)\nRequired runtime: \(runtime.rawValue)"
        } else {
            updated = try old.removingEndorsement(launcher)
            details = "Remove this launcher’s endorsement for the selected script.\n\(launcher)"
        }
        let encoded = try encode(updated)
        let decision = try await review(title: runtime == nil ? "Remove Launcher Endorsement?" : "Endorse Verified Launcher?",
            details: details, blessing: updated, evidence: evidence, confirm: runtime == nil ? "Remove Endorsement" : "Endorse Launcher",
            revision: revision, caller: caller, validate: check)
        try await verification.revalidate()
        try check()
        try caller.accept()
        try store.write(encoded, account: account(path))
        decision.record(using: authentication)
    }

    private func encode(_ blessing: ScriptBlessing) throws -> Data {
        let encoder = PropertyListEncoder(); encoder.outputFormat = .binary
        let encoded = try encoder.encode(blessing)
        guard encoded.count <= 1024 * 1024 else { throw AuthorizationFailure("Script and Blessing metadata exceed the 1 MiB storage limit.") }
        return encoded
    }
    private func validate(_ value: ScriptBlessing) throws {
        guard !stopped, try load(value.path)?.revision == value.revision else { throw AuthorizationFailure("Blessing changed or was revoked.") }
        try value.validateFile()
    }
    @MainActor struct Context {
        let decision: (String, SecretGateRequestClassification) -> ScriptCapabilityDecision
        let scoped: Bool
        let processes: [ProcessExecution]
        let revisions: [UUID]
        let validatePending: () throws -> Void
        let controllers: [ExecutionEvidence]
        let seals: RequestSeals
        let validateControllers: ([ExecutionEvidence.Verification]) throws -> Void

        func validate(using verifications: [ExecutionEvidence.Verification]) throws {
            try validatePending()
            try validateControllers(verifications)
        }

        func verifyControllers() async throws -> [ExecutionEvidence.Verification] {
            var result: [ExecutionEvidence.Verification] = []
            for controller in controllers { result.append(try await controller.verify(seals: seals)) }
            return result
        }
    }

    @concurrent private static func scriptRunners(in chain: [ProcessExecution]) async throws -> [ProcessExecution] {
        var requirement: SecRequirement?
        // Retired runners still require approval; they cannot regain ordinary policy after an update.
        let ancestryRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and (identifier \"dev.mxcl.irnbru.bru\" or identifier \"dev.mxcl.irnbru.cli\") and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard SecRequirementCreateWithString(ancestryRequirement as CFString, [], &requirement) == errSecSuccess, let requirement else { throw AuthorizationFailure("Invalid runner requirement.") }
        return chain.filter { liveProcessSigningInformation(pid: $0.pid, requirement: requirement)?.matchesRequirement == true }
    }

    func captureContext(for evidence: ExecutionEvidence, ancestorsOnly: Bool = false, gitSSH: GitSSHOperation? = nil, seals: RequestSeals) async throws -> Context {
        let chain = ancestorsOnly ? evidence.ancestors : [evidence.target] + evidence.ancestors
        let runners = try await Self.scriptRunners(in: chain)
        // A known controller that changes identity must fail validation, not disappear into ordinary policy.
        let active = executions.values.filter { execution in
            chain.contains { $0.pid == execution.evidence.target.pid && $0.started == execution.evidence.target.started }
        }
        let unknownRunner = runners.contains { runner in !active.contains { $0.evidence.target == runner } }
        // The child must be in this request's original ancestry, not a sibling of the runner.
        let validInterpreters = active.filter { (try? $0.interpreter.validate()) != nil }
        let missingChild = validInterpreters.count != active.count || active.contains { !chain.contains($0.interpreter) }
        // The approval timer only checks liveness. Full validation gates release.
        let checkPending = { [self] in
            guard !stopped else { throw AuthorizationFailure("Script service stopped.") }
            for execution in active {
                try execution.cancellation.validate()
                try execution.evidence.target.validate()
                if validInterpreters.contains(where: { $0.interpreter == execution.interpreter }) { try execution.interpreter.validate() }
                guard executions[execution.evidence.target]?.blessing.revision == execution.blessing.revision else { throw AuthorizationFailure("Script execution ended.") }
            }
        }
        return Context(decision: { gate, classification in
            if unknownRunner || missingChild { return .approvalRequired }
            return ScriptCapabilityDecision.resolve(active.map { $0.blessing.declaration }, gate: gate, classification: classification, gitSSH: gitSSH)
        }, scoped: !runners.isEmpty || !active.isEmpty,
           processes: runners + active.map(\.interpreter).sorted { $0.pid < $1.pid },
           revisions: active.map { $0.blessing.revision }.sorted { $0.uuidString < $1.uuidString },
           validatePending: checkPending, controllers: active.map(\.evidence), seals: seals, validateControllers: { verifications in
            guard verifications.count == active.count else { throw AuthorizationFailure("Script verification changed.") }
            for (index, execution) in active.enumerated() {
                try self.validate(execution.blessing)
                try verifications[index].validateCurrent(execution.evidence)
            }
        })
    }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try ScriptPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in MainActor.assumeIsolated {
                guard let self else { return }
                if xpc_get_type(message) == XPC_TYPE_ERROR {
                    peer.cancellation.cancel()
                    if self.executions[peer.execution]?.cancellation === peer.cancellation {
                        self.executions.removeValue(forKey: peer.execution)
                    }
                } else { self.handle(message, peer: peer) }
            } }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    private func handle(_ message: xpc_object_t, peer: ScriptPeer) {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let reply = xpc_dictionary_create_reply(message) else { return }
        let finish: (Result<Data, Error>) -> Void = { result in
            switch result {
            case .success(let data): xpc_dictionary_set_bool(reply, "ok", true); data.withUnsafeBytes { xpc_dictionary_set_data(reply, "contents", $0.baseAddress, $0.count) }
            case .failure(let error): xpc_dictionary_set_string(reply, "error", error.localizedDescription)
            }
            xpc_connection_send_message(peer.connection, reply)
        }
        do {
            guard !stopped, !peer.busy, reviews.count < 8,
                  av_xpc_message_matches_execution(message, peer.execution.pid, peer.execution.version, peer.execution.uid, peer.execution.session),
                  let value = xpc_dictionary_get_value(message, "request"), xpc_get_type(value) == XPC_TYPE_DATA,
                  xpc_data_get_length(value) <= 256 * 1024, let bytes = xpc_data_get_bytes_ptr(value) else { throw AuthorizationFailure("Invalid or excessive script request.") }
            let request = try JSONDecoder().decode(ScriptWireRequest.self, from: Data(bytes: bytes, count: xpc_data_get_length(value)))
            let bundled = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("MacOS/bru").path
            if peer.execution.path != bundled { try InstallationStore.validateCLIExecutable(peer.execution.path) }
            peer.busy = true
            Task { @MainActor in
                defer { peer.busy = false }
                do {
                    let running = request.operation == "run" || request.operation == "register"
                    let verified = try await ExecutionEvidence.inspect(peer.execution, requiredTarget: peer.execution.path,
                                                                       kind: running ? .blessedScriptRun : .scriptRunner)
                    try verified.validateCurrent(verified.evidence)
                    finish(.success(try await perform(request, peer: peer, verification: verified)))
                }
                catch { finish(.failure(error)) }
            }
        } catch { finish(.failure(error)) }
    }
    private func perform(_ request: ScriptWireRequest, peer: ScriptPeer, verification: ExecutionEvidence.Verification) async throws -> Data {
        let evidence = verification.evidence
        try peer.cancellation.validate()
        guard let authentication, !stopped else { throw AuthorizationFailure("Script service unavailable.") }
        if request.operation == "secret" {
            guard !peer.registered, peer.prepared == nil, request.arguments.count == 1,
                  let name = request.arguments.first, VaultStore.validSecretName(name) else { throw AuthorizationFailure("Invalid secret request.") }
            // The requesting CLI is a child of the script, not its controlling runner.
            let scope = try await captureContext(for: evidence, ancestorsOnly: true, seals: verification.seals)
            let controllers = try await scope.verifyControllers()
            try verification.validateCurrent(evidence)
            try scope.validate(using: controllers)
            guard scope.decision("secret/" + name, .secretDump) == .allow else {
                throw AuthorizationFailure("A running Blessed Script must declare full access to this named secret.")
            }
            let value = try VaultStore().userSecret(name)
            try scope.validate(using: controllers); try verification.validateCurrent(evidence); try peer.cancellation.validate()
            return Data(value.utf8)
        }
        if request.operation == "finish" {
            if executions[peer.execution]?.cancellation === peer.cancellation { executions.removeValue(forKey: peer.execution) }
            peer.prepared = nil
            return Data()
        }
        if request.operation == "register" {
            guard !peer.registered, executions.count < 64, let (blessing, arguments, controller, authenticationRevision) = peer.prepared, let pid = request.child else { throw AuthorizationFailure("No prepared script execution.") }
            guard authentication.currentRevision == authenticationRevision else { throw AuthorizationFailure("Authentication policy changed before execution.") }
            try validate(blessing); try verification.validateCurrent(controller)
            let child = try ProcessExecution.capture(pid)
            var raw = AVProcessIdentity(), parent = AVProcessIdentity()
            guard av_process_identity(pid, &raw), av_original_parent_identity(&raw, &parent),
                  parent.pid == peer.execution.pid, parent.pidversion == peer.execution.version,
                  child.uid == peer.execution.uid, child.session == peer.execution.session, child.path == (try blessing.declaration.executable) else { throw AuthorizationFailure("Interpreter is not this runner's original child.") }
            if blessing.declaration.usesShellSnapshot && blessing.declaration.interpreter.hasPrefix("/bin/") {
                var requirement: SecRequirement?
                guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement,
                  liveProcessSigningInformation(pid: pid, requirement: requirement)?.matchesRequirement == true else { throw AuthorizationFailure("Cannot verify Apple shell.") }
            }
            guard try processArguments(pid) == blessing.declaration.interpreterArguments(arguments, scriptPath: blessing.path) else { throw AuthorizationFailure("Interpreter identity or invocation changed.") }
            try child.validate(); try peer.cancellation.validate()
            executions[peer.execution] = Execution(blessing: blessing, evidence: evidence, interpreter: child, cancellation: peer.cancellation)
            peer.registered = true; peer.prepared = nil
            return Data()
        }
        guard !peer.registered, peer.prepared == nil, ["bless", "run", "unbless"].contains(request.operation), request.path.hasPrefix("/"), request.path.utf8.count < 4096,
              request.path == URL(fileURLWithPath: request.path).standardizedFileURL.resolvingSymlinksInPath().path,
              request.arguments.count < 1024, request.arguments.joined().utf8.count < 128 * 1024 else { throw AuthorizationFailure("Invalid script command.") }
        let old = try load(request.path, requireValid: request.operation == "run"), revision = authentication.currentRevision
        let caller = CallerReview { (try? peer.cancellation.validate()) != nil && (try? evidence.target.validate()) != nil }
        defer { caller.finish() }
        let check = { [self] in
            try evidence.validateProcess(); try peer.cancellation.validate()
            guard !stopped, authentication.currentRevision == revision, try load(request.path, requireValid: request.operation == "run")?.revision == old?.revision else { throw AuthorizationFailure("Script or authentication settings changed during review.") }
        }
        if request.operation == "unbless" {
            guard let old else { throw AuthorizationFailure("No Blessing for this path.") }
            try await revoke(path: request.path, revision: old.revision, verification: verification, caller: caller, validateRequester: check)
            return Data()
        }
        let contents = try readBlessedScript(path: request.path)
        if request.operation == "bless" {
            let replacement = try ScriptBlessing.replacement(at: request.path, contents: contents, existing: old) {
                guard request.endorse else { return [:] }
                guard let launcher = evidence.launchers.first, let runtime = launcher.runtime.secretGateAdmissionRequirement else {
                    throw AuthorizationFailure("No eligible Verified Launcher to endorse.")
                }
                return [launcher.requirement: runtime]
            }
            guard let blessing = replacement else {
                try check()
                if let old { try validate(old) }
                return Data("already blessed".utf8)
            }
            let encoded = try encode(blessing)
            let details = blessing.endorsedLaunchers.isEmpty ? "Runs that grant authority require approval until a Verified Launcher is endorsed."
                : "The Verified Launchers listed below will be able to run this reviewed version automatically."
            let decision = try await review(title: old == nil ? "Bless Script?" : "Review Blessed Script Changes?", details: details, blessing: blessing, evidence: evidence,
                             previous: old?.contents, confirm: request.endorse ? "Bless and Endorse Launcher" : "Bless Script", revision: old?.revision, caller: caller, validate: check)
            try await verification.revalidate()
            try check(); try blessing.validateFile()
            try caller.accept()
            try store.write(encoded, account: account(request.path))
            decision.record(using: authentication)
            return Data()
        }
        guard let old else { throw AuthorizationFailure("Script has not been blessed. Run bru bless PATH first.") }
        guard old.contents == contents else { throw AuthorizationFailure("Blessed Script changed. Run bru bless PATH to review the update.") }
        var decision = ReviewDecision.automatic(window: nil)
        if old.requiresRunApproval(evidence) {
            let reason = evidence.intermediaryOffer == nil ? evidence.launcherInheritanceBlocked
                : "Trusting this intermediary lets it use the launcher’s permissions. It does not endorse the launcher for this script."
            let details = evidence.launcherVerificationFailure ?? reason ?? "This script is blessed. No endorsed Verified Launcher is in the current process chain. Allow this invocation with the script’s declared permissions."
            let invocation = "bru run \(request.path)\nArguments: \(request.arguments.count)"
            decision = try await review(title: "Run Blessed Script?", details: details, blessing: old, evidence: evidence,
                                        confirm: "Run Blessed Script", revision: old.revision, invocation: invocation, arguments: request.arguments, caller: caller, validate: check)
        }
        try await verification.revalidate()
        try check(); try validate(old)
        try caller.accept()
        let reviewed: ScriptBlessing
        if case let .endorse(launcher, runtime) = decision {
            reviewed = try old.endorsing(launcher.requirement, runtime: runtime)
            try store.write(encode(reviewed), account: account(request.path))
        } else {
            reviewed = old
        }
        // Register independently captures and validates the exact post-save route
        // before accepting the interpreter. Saving trust never edits the blessing.
        var expected = evidence
        if case let .trust(route) = decision {
            guard evidence.intermediaryOffer == route,
                  let updated = evidence.expectedAfterTrust(try route.save(in: evidence.settings)) else {
                throw AuthorizationFailure("Intermediary changed during review.")
            }
            expected = updated
        }
        peer.prepared = (reviewed, request.arguments, expected, revision)
        decision.record(using: authentication)
        return contents
    }
    private func review(title: String, details: String, blessing: ScriptBlessing, evidence: ExecutionEvidence,
                        previous: Data? = nil, confirm: String, revision: UUID?, invocation: String? = nil, arguments: [String] = [],
                        caller: CallerReview, validate: @escaping () throws -> Void) async throws -> ReviewDecision {
        guard reviews.count < 8 else { throw AuthorizationFailure("Too many pending script approvals.") }
        try validate()
        let endorsements = blessing.endorsedLaunchers.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value.rawValue] }
        guard let authentication else { throw AuthorizationFailure("Script service unavailable.") }
        let ticket = try authentication.reviewWindow(evidence: evidence, action: confirm, subject: blessing.path,
            revision: revision, binding: [blessing.digest, evidence.workingDirectory] + endorsements + arguments)
        if let window = authentication.matchingReview(ticket) { return .automatic(window: window) }
        caller.begin(confirm + " · " + URL(fileURLWithPath: blessing.path).lastPathComponent)
        let id = UUID()
        var finish: ((ReviewDecision) -> Void)?
        let resolve: (ReviewDecision) -> Void = { decision in
            let callback = finish; finish = nil; callback?(decision)
        }
        var prompt: ApprovalTouchID?
        reviews[id] = { prompt?.cancelAuthentication(); resolve(.denied) }
        defer { reviews.removeValue(forKey: id) }
        let authenticationRevision = authentication.currentRevision
        func checkPending() throws {
            try caller.validate()
            guard !stopped, authentication.currentRevision == authenticationRevision else {
                throw AuthorizationFailure("Script service or authentication changed during review.")
            }
        }
        while ApprovalCard.availableSlot == nil {
            try checkPending()
            try await Task.sleep(for: .milliseconds(250))
        }
        try validate()
        guard let slot = ApprovalCard.availableSlot else { throw AuthorizationFailure("No approval window is available.") }
        let requester = evidence.launchers.first
        let offer = invocation == nil ? nil : evidence.intermediaryOffer
        let warning = blessing.declaration.interpreterWarning
        let needsReview = invocation == nil || warning != nil
        var summary = ApprovalSummary(id: id, title: warning == nil ? title : "⚠︎ Interpreter warning · " + title, credential: blessing.path,
            launcher: requester?.name ?? offer?.launcher.name ?? (evidence.kind == .managementApp ? "IrnBru settings" : "Unverified Launcher"),
            classification: invocation == nil ? "Script Blessing" : "Script execution",
            details: details, remembersApproval: !needsReview && ticket != nil, canDenyTwoMinutes: false)
        summary.approvalDuration = ticket?.summary.approvalDuration ?? .standard
        summary.appleSignedIntermediary = offer?.appleSigned
        summary.intermediaryPath = offer?.path
        summary.intermediaryIdentity = offer?.identity
        summary.describeLauncher(requester)
        summary.launcherRequirement = requester?.requirement
        summary.approvalReason = (warning.map { $0 + "\n\n" } ?? "") + "\(URL(fileURLWithPath: blessing.path).lastPathComponent)\n\(details)"
        var window: ScriptReview?
        weak var compactCard: ApprovalCard?
        let primaryAction = ticket?.summary.opensWindowByDefault == true ? summary.approvalDuration.allowTitle : confirm
        var approvedInReview = false
        let showReview: (LauncherIntermediary?) -> Void = { trust in
            guard finish != nil else { return }
            let caller = ApprovalCard.callerDetails(evidence, launcher: requester)
            if window == nil || offer != nil {
                window?.touchID.cancelAuthentication()
                window?.orderOut(nil)
                window = ScriptReview(title: title, details: [details, ticket?.summary.windowNotice].compactMap { $0 }.joined(separator: "\n\n"),
                                      caller: caller, invocation: invocation, requesterName: summary.launcher, verifiedLauncher: requester,
                                      blessing: blessing, previous: previous, confirm: trust == nil ? confirm : "Run Once & Save Trust", offersWindowChoice: ticket?.summary.offersWindowChoice == true,
                                      approvalDuration: summary.approvalDuration, requiresTouchID: authentication.requiresTouchID) { timed in
                    guard finish != nil else { return }
                    approvedInReview = true
                    if let trust { resolve(.trust(trust)) }
                    else if let ticket, timed || ticket.summary.opensWindowByDefault { resolve(.timed(ticket)) }
                    else { resolve(.allowed) }
                }
            }
            compactCard?.touchID.cancelAuthentication()
            window?.present(using: authentication, action: trust == nil ? primaryAction : "Run Once & Save Trust")
        }
        let card = ApprovalCard(summary: summary, evidence: evidence, slot: slot, launcher: requester,
                                requiresTouchID: authentication.requiresTouchID, allowTitle: needsReview ? "Review…" : nil,
                                canConfigure: true, showsDetails: !needsReview, isBlessing: invocation == nil, details: { showReview(nil) }) { action in
            switch action {
            case "allow", "allowOnce": if needsReview { showReview(nil) } else { resolve(.allowed) }
            case "allowIntermediary":
                guard let offer, let alert = ApprovalCard.trustConfirmation(summary, launcher: offer.launcher),
                      alert.runModal() == .alertSecondButtonReturn, finish != nil else { return }
                if needsReview { showReview(offer) } else { resolve(.trust(offer)) }
            case "allowTimed": if !needsReview, let ticket { resolve(.timed(ticket)) }
            case "deny": resolve(.denied)
            default: break
            }
        }
        compactCard = card
        card.configure = { [weak self] card in
            guard card.attachedSheet == nil else { return }
            guard invocation != nil, let requester, let runtime = requester.runtime.secretGateAdmissionRequirement else {
                self?.openConfiguration(blessing.path)
                return
            }
            let heading = "Endorse \(requester.name) for this script?"
            let disclosure = (warning.map { $0 + "\n\n" } ?? "") +
                "Endorsing lets this Verified Launcher run this script without approval.\n\n\(blessing.path)\n\(requester.requirement)\n\(runtime.title)"
            let sheet = ApprovalConfirmation(title: heading, details: disclosure, confirm: "Endorse and Run",
                alternative: "Open Blessed Scripts", isSheet: true, confirmOnReturn: false)
            card.beginSheet(sheet) { response in
                if response == .alertFirstButtonReturn { resolve(.endorse(requester, runtime)) }
                if response == .alertThirdButtonReturn { self?.openConfiguration(blessing.path) }
            }
        }
        var requesterCancelled = false
        let monitor = Task { @MainActor in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)); try checkPending() }
                catch {
                    guard !Task.isCancelled else { return }
                    prompt?.cancelAuthentication()
                    try? caller.validate()
                    requesterCancelled = true; resolve(.denied); return
                }
            }
        }
        defer { monitor.cancel(); window?.close(); card.close() }
        let decision = await withCheckedContinuation { continuation in
            finish = { continuation.resume(returning: $0) }
            card.present()
            if !needsReview { card.listenForTouchID(using: authentication, action: primaryAction) }
        }
        while requesterCancelled && !stopped && card.isConfiguring {
            try await Task.sleep(for: .milliseconds(250))
        }
        if case .denied = decision { throw AuthorizationFailure("Denied or script review cancelled.") }
        try validate()
        if approvedInReview, let window {
            card.touchID.cancelAuthentication()
            card.orderOut(nil)
            prompt = window.touchID
        } else {
            window?.touchID.cancelAuthentication()
            window?.orderOut(nil)
            prompt = card.touchID
        }
        let action = switch decision {
        case .trust: "Run Once & Save Trust"
        case .endorse: "Endorse and Run"
        case .timed(let ticket): ticket.summary.approvalDuration.allowTitle
        default: confirm
        }
        try await authentication.authenticate(in: prompt, action: action)
        return decision
    }
}
