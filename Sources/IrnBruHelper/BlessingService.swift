import AppKit
import CryptoKit
import Security
@preconcurrency import XPC
import IrnBruAuthorization
import IrnBruInstallation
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
    private var reviews: [UUID: ScriptReview] = [:]
    private struct Execution {
        let blessing: ScriptBlessing
        let evidence: ExecutionEvidence
        let interpreter: ProcessExecution
        let cancellation: RequestCancellation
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
        stopped = true; reviews.values.forEach { $0.cancel() }; executions.removeAll()
        if let listener { xpc_connection_cancel(listener) }
    }
    private func account(_ path: String) -> String { SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined() }
    private func load(_ path: String) throws -> ScriptBlessing? {
        guard let data = try store.read(account(path)) else { return nil }
        let value = try PropertyListDecoder().decode(ScriptBlessing.self, from: data)
        guard value.path == path, try ScriptDeclaration(contents: value.contents) == value.declaration else { throw AuthorizationFailure("Invalid Blessing record.") }
        return value
    }
    func snapshot() throws -> Data {
        guard !stopped else { throw AuthorizationFailure("Script service unavailable.") }
        let names = try store.names()
        guard names.count <= 1024 else { throw AuthorizationFailure("Too many Blessings to display.") }
        let records = try names.compactMap { name -> ScriptBlessingSummary? in
            guard let data = try store.read(name) else { return nil }
            return ScriptBlessingSummary(try PropertyListDecoder().decode(ScriptBlessing.self, from: data))
        }.sorted { $0.path < $1.path }
        return try JSONEncoder().encode(records)
    }
    func revoke(path: String, revision: UUID, validateRequester: @escaping () throws -> Void = {}) async throws {
        guard let authentication, let old = try load(path), old.revision == revision, reviews.count < 8 else { throw AuthorizationFailure("Blessing changed or is unavailable.") }
        let authRevision = authentication.currentRevision
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let check = { [self] in
            try validateRequester()
            guard !stopped, ContinuousClock.now < deadline, authentication.currentRevision == authRevision, try load(path)?.revision == revision else { throw AuthorizationFailure("Blessing changed during revocation.") }
        }
        try await review(title: "Revoke Irn Script?", details: "Revokes this Blessing and all its Launcher Endorsements.", blessing: old, confirm: "Revoke Irn Script", validate: check)
        try await authentication.authenticate(); try check(); try store.delete(account(path))
        ApprovalCounts.shared.record(.manualApproval)
    }
    func endorse(path: String, revision: UUID, launcher: String, name: String, runtime: LauncherRuntimeRequirement,
                 validateRequester: @escaping () throws -> Void) async throws {
        guard let authentication, let old = try load(path), old.revision == revision, reviews.count < 8 else {
            throw AuthorizationFailure("Blessing changed or is unavailable.")
        }
        let authRevision = authentication.currentRevision
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let check = { [self] in
            try validateRequester()
            guard authentication.currentRevision == authRevision, ContinuousClock.now < deadline else {
                throw AuthorizationFailure("Script review expired or authentication settings changed.")
            }
            try validate(old)
        }
        try check()
        let updated = try old.endorsing(launcher, runtime: runtime)
        let encoded = try encode(updated)
        let details = "Allow \(name) to run this exact script automatically.\n\(launcher)\nRequired runtime: \(runtime.rawValue)"
        try await review(title: "Endorse Verified Launcher?", details: details, blessing: updated, confirm: "Endorse Launcher", validate: check)
        try await authentication.authenticate()
        try check()
        try store.write(encoded, account: account(path))
        ApprovalCounts.shared.record(.manualApproval)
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
    // Captured at request submission, then rechecked before credential/signature release.
    func context(for evidence: ExecutionEvidence, ancestorsOnly: Bool = false) throws -> (decision: (String, SecretGateRequestClassification) -> ScriptCapabilityDecision, validate: () throws -> Void, scoped: Bool) {
        let chain = ancestorsOnly ? evidence.ancestors : [evidence.target] + evidence.ancestors
        var requirement: SecRequirement?
        // Retired runners still require approval; they cannot regain ordinary policy after an update.
        let ancestryRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and (identifier \"dev.mxcl.irnbru.bru\" or identifier \"dev.mxcl.irnbru.cli\") and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard SecRequirementCreateWithString(ancestryRequirement as CFString, [], &requirement) == errSecSuccess, let requirement else { throw AuthorizationFailure("Invalid runner requirement.") }
        let runners = chain.filter { liveProcessSigningInformation(pid: $0.pid, requirement: requirement)?.matchesRequirement == true }
        // A known controller that changes identity must fail validation, not disappear into ordinary policy.
        let active = executions.values.filter { execution in
            chain.contains { $0.pid == execution.evidence.target.pid && $0.started == execution.evidence.target.started }
        }
        let unknownRunner = runners.contains { runner in !active.contains { $0.evidence.target == runner } }
        for execution in active { try validate(execution.blessing); try execution.cancellation.validate(); try execution.evidence.validate() }
        // The child must be in this request's original ancestry, not a sibling of the runner.
        let validInterpreters = active.filter { (try? $0.interpreter.validate()) != nil }
        let missingChild = validInterpreters.count != active.count || active.contains { !chain.contains($0.interpreter) }
        let check = { [self] in
            guard !stopped else { throw AuthorizationFailure("Script service stopped.") }
            for execution in active {
                try validate(execution.blessing); try execution.cancellation.validate(); try execution.evidence.validate()
                if validInterpreters.contains(where: { $0.interpreter == execution.interpreter }) { try execution.interpreter.validate() }
                guard executions[execution.evidence.target]?.blessing.revision == execution.blessing.revision else { throw AuthorizationFailure("Script execution ended.") }
            }
        }
        return ({ gate, classification in
            if unknownRunner || missingChild { return .approvalRequired }
            return ScriptCapabilityDecision.resolve(active.map { $0.blessing.declaration }, gate: gate, classification: classification)
        }, check, !runners.isEmpty || !active.isEmpty)
    }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try ScriptPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in MainActor.assumeIsolated {
                guard let self else { return }
                if xpc_get_type(message) == XPC_TYPE_ERROR { peer.cancellation.cancel(); self.executions.removeValue(forKey: peer.execution) }
                else { self.handle(message, peer: peer) }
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
            let evidence = try ExecutionEvidence.capture(pid: peer.execution.pid, requiredTarget: peer.execution.path, kind: .scriptRunner)
            guard evidence.target == peer.execution else { throw AuthorizationFailure("Runner changed.") }
            peer.busy = true
            Task { @MainActor in
                defer { peer.busy = false }
                do { finish(.success(try await perform(request, peer: peer, evidence: evidence))) }
                catch { finish(.failure(error)) }
            }
        } catch { finish(.failure(error)) }
    }
    private func perform(_ request: ScriptWireRequest, peer: ScriptPeer, evidence: ExecutionEvidence) async throws -> Data {
        try peer.cancellation.validate()
        guard let authentication, !stopped else { throw AuthorizationFailure("Script service unavailable.") }
        if request.operation == "secret" {
            guard !peer.registered, peer.prepared == nil, request.arguments.count == 1,
                  let name = request.arguments.first, VaultStore.validSecretName(name) else { throw AuthorizationFailure("Invalid secret request.") }
            // The requesting CLI is a child of the script, not its controlling runner.
            let scope = try context(for: evidence, ancestorsOnly: true)
            guard scope.decision("secret/" + name, .secretDump) == .allow else {
                throw AuthorizationFailure("A running Irn Script must declare full access to this named secret.")
            }
            let value = try VaultStore().userSecret(name)
            try scope.validate(); try evidence.validate(); try peer.cancellation.validate()
            return Data(value.utf8)
        }
        if request.operation == "finish" { executions.removeValue(forKey: peer.execution); peer.prepared = nil; return Data() }
        if request.operation == "register" {
            guard !peer.registered, executions.count < 64, let (blessing, arguments, controller, authenticationRevision) = peer.prepared, let pid = request.child else { throw AuthorizationFailure("No prepared script execution.") }
            guard authentication.currentRevision == authenticationRevision else { throw AuthorizationFailure("Authentication policy changed before execution.") }
            try validate(blessing); try controller.validate()
            let child = try ProcessExecution.capture(pid)
            var raw = AVProcessIdentity(), parent = AVProcessIdentity()
            guard av_process_identity(pid, &raw), av_original_parent_identity(&raw, &parent),
                  parent.pid == peer.execution.pid, parent.pidversion == peer.execution.version,
                  child.uid == peer.execution.uid, child.session == peer.execution.session, child.path == (try blessing.declaration.executable) else { throw AuthorizationFailure("Interpreter is not this runner's original child.") }
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess, let requirement,
                  liveProcessSigningInformation(pid: pid, requirement: requirement)?.matchesRequirement == true,
                  try processArguments(pid) == blessing.declaration.interpreterArguments(arguments) else { throw AuthorizationFailure("Interpreter identity or invocation changed.") }
            try child.validate(); try peer.cancellation.validate()
            executions[peer.execution] = Execution(blessing: blessing, evidence: controller, interpreter: child, cancellation: peer.cancellation)
            peer.registered = true; peer.prepared = nil
            return Data()
        }
        guard !peer.registered, peer.prepared == nil, ["bless", "run", "unbless"].contains(request.operation), request.path.hasPrefix("/"), request.path.utf8.count < 4096,
              request.path == URL(fileURLWithPath: request.path).standardizedFileURL.resolvingSymlinksInPath().path,
              request.arguments.count < 1024, request.arguments.joined().utf8.count < 128 * 1024 else { throw AuthorizationFailure("Invalid script command.") }
        let old = try load(request.path), revision = authentication.currentRevision
        let deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let check = { [self] in
            try evidence.validate(); try peer.cancellation.validate()
            guard !stopped, ContinuousClock.now < deadline, authentication.currentRevision == revision, try load(request.path)?.revision == old?.revision else { throw AuthorizationFailure("Script or authentication settings changed during review.") }
        }
        if request.operation == "unbless" {
            guard let old else { throw AuthorizationFailure("No Blessing for this path.") }
            try await revoke(path: request.path, revision: old.revision, validateRequester: check)
            return Data()
        }
        let contents = try readBlessedScript(path: request.path)
        var endorsed: [String: LauncherRuntimeRequirement] = [:]
        if request.endorse, let launcher = evidence.launchers.first, let runtime = launcher.runtime.secretGateAdmissionRequirement { endorsed[launcher.requirement] = runtime }
        guard !request.endorse || !endorsed.isEmpty else { throw AuthorizationFailure("No eligible Verified Launcher to endorse.") }
        let blessing = try ScriptBlessing(path: request.path, contents: contents, endorsedLaunchers: endorsed)
        let encoded = try encode(blessing)
        if request.operation == "bless" {
            var details = request.endorse ? "Endorse ONLY \(evidence.launchers.first!.name) for this exact Blessing.\n\(evidence.launchers.first!.requirement)\n" : "No Verified Launchers endorsed. Runs that grant authority require Approval.\n"
            if old != nil { details += "Previous endorsements are replaced by the choice above.\n" }
            details += "Sourced files, commands resolved through PATH, and other external inputs are not covered by this Blessing."
            try await review(title: "Review Irn Script", details: details, blessing: blessing, previous: old?.contents, confirm: request.endorse ? "Bless and Endorse Launcher" : "Bless Irn Script", validate: check)
            try await authentication.authenticate(); try check(); try blessing.validateFile()
            try store.write(encoded, account: account(request.path))
            ApprovalCounts.shared.record(.manualApproval)
            return Data()
        }
        guard let old, old.contents == contents, old.declaration == blessing.declaration else { throw AuthorizationFailure("Irn Script has not been reviewed or has changed. Run bru bless PATH first.") }
        let grantsAuthority = old.declaration.inherit || !old.declaration.capabilities.isEmpty
        let needsApproval = grantsAuthority && !evidence.launchers.prefix(1).contains(where: { old.endorses(requirement: $0.requirement, runtime: $0.runtime) })
        if needsApproval {
            let details = "Launcher: \(evidence.launchers.first?.name ?? "Unverified Launcher")\nWorking directory: \(evidence.workingDirectory)\nArguments: \(request.arguments.debugDescription)\n\nApprove this invocation under the declared capability ceiling."
            try await review(title: "Run Irn Script?", details: details, blessing: old, confirm: "Approve and Run", validate: check)
            try await authentication.authenticate()
        }
        try check(); try validate(old)
        peer.prepared = (old, request.arguments, evidence, revision)
        ApprovalCounts.shared.record(needsApproval ? .manualApproval : .automaticApproval)
        return contents
    }
    private func review(title: String, details: String, blessing: ScriptBlessing, previous: Data? = nil, confirm: String, validate: @escaping () throws -> Void) async throws {
        let id = UUID(), deadline = ContinuousClock.now.advanced(by: .seconds(300))
        let window = ScriptReview(title: title, summary: title + "\nReview the complete script and requested authority before approving.", details: details, blessing: blessing, previous: previous, confirm: confirm, slot: reviews.count)
        reviews[id] = window
        let expiry = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                do { try validate(); if ContinuousClock.now >= deadline { window.cancel(); return } }
                catch { window.cancel(); return }
            }
        }
        defer { expiry.cancel(); reviews.removeValue(forKey: id); window.close() }
        try await window.answer(validate: validate)
    }
}
