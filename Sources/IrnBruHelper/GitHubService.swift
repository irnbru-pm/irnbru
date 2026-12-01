import Foundation
@preconcurrency import XPC
import IrnBruAuthorization
import IrnBruInstallation
import CProcessInfo

// XPC objects are retained, thread-safe references. They never enter UI snapshots.
private final class GitHubPeer: @unchecked Sendable {
    let connection: xpc_connection_t
    let execution: ProcessExecution
    let cancellation = RequestCancellation()
    init(_ connection: xpc_connection_t) throws {
        self.connection = connection
        execution = try ProcessExecution.capture(xpc_connection_get_pid(connection))
        guard execution.uid == getuid(), xpc_connection_get_euid(connection) == getuid() else {
            throw AuthorizationFailure("Wrong user session.")
        }
    }
}

@MainActor final class GitHubService {
    // Successful generations are immutable for this helper's lifetime. Live code
    // identity is still verified for every request; future GC must invalidate this cache.
    private var verifiedGenerations: Set<String> = []
    private var listener: xpc_connection_t?
    let approvals: ToolApprovals
    init(approvals: ToolApprovals) { self.approvals = approvals }
    func start() throws {
        let listener = xpc_connection_create_mach_service("dev.mxcl.irnbru.approval", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gh\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard xpc_connection_set_peer_code_signing_requirement(listener, requirement) == 0 else {
            throw AuthorizationFailure("Cannot set gh peer requirement.")
        }
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [weak self] event in
            MainActor.assumeIsolated { self?.accept(event) }
        }
        xpc_connection_activate(listener)
    }
    func stop() { if let listener { xpc_connection_cancel(listener) }; approvals.cancelAll() }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try GitHubPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if xpc_get_type(message) == XPC_TYPE_ERROR {
                        peer.cancellation.cancel()
                        self.approvals.cancel(peer.execution)
                    } else { self.handle(message, peer: peer) }
                }
            }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    private func handle(_ message: xpc_object_t, peer: GitHubPeer) {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY,
              let response = xpc_dictionary_create_reply(message) else { return }
        let finish: (Result<String?, Error>, Bool, String?) -> Void = { result, human, key in
            switch result {
            case .success(let value):
                xpc_dictionary_set_bool(response, "ok", true)
                if let value, let key {
                    let secrets = xpc_dictionary_create_empty()
                    xpc_dictionary_set_string(secrets, key, value)
                    xpc_dictionary_set_value(response, "secrets", secrets)
                }
                if human { xpc_dictionary_set_string(response, "human_approval_decision", "approved") }
            case .failure(let error):
                xpc_dictionary_set_bool(response, "ok", false)
                xpc_dictionary_set_string(response, "error", error.localizedDescription)
                if human { xpc_dictionary_set_string(response, "human_approval_decision", "denied") }
            }
            xpc_connection_send_message(peer.connection, response)
        }
        do {
            guard av_xpc_message_matches_execution(message, peer.execution.pid, peer.execution.version,
                                                   peer.execution.uid, peer.execution.session) else {
                throw AuthorizationFailure("Request execution identity changed.")
            }
            try peer.execution.validate()
            let op = try string(message, "op", max: 32)
            let operation: CredentialOperation
            let key: String
            switch op {
            case "keys":
                operation = .use
                guard try string(message, "tool", max: 16) == "gh",
                      let keys = xpc_dictionary_get_value(message, "keys"), xpc_get_type(keys) == XPC_TYPE_ARRAY,
                      xpc_array_get_count(keys) == 1 else { throw AuthorizationFailure("Invalid credential selection.") }
                let item = xpc_array_get_value(keys, 0)
                guard
                      xpc_get_type(item) == XPC_TYPE_STRING, xpc_string_get_length(item) <= 512,
                      let text = xpc_string_get_string_ptr(item) else { throw AuthorizationFailure("Invalid credential selection.") }
                key = String(cString: text)
            case "gh-save": operation = .save; key = try string(message, "key", max: 512)
            case "gh-delete": operation = .delete; key = try string(message, "key", max: 512)
            default: throw AuthorizationFailure("Unsupported gh operation.")
            }
            let proposed = operation == .save ? try string(message, "value", max: 64 * 1024) : nil
            Task { @MainActor in
                await handleVerified(message, peer: peer, operation: operation, key: key, proposed: proposed, finish: finish)
            }
        } catch { finish(.failure(error), false, nil) }
    }

    private func handleVerified(_ message: xpc_object_t, peer: GitHubPeer, operation: CredentialOperation, key: String,
                                proposed: String?, finish: @escaping (Result<String?, Error>, Bool, String?) -> Void) async {
        do {
            let target = peer.execution.path
            let verification = try await Self.inspect(peer.execution, verifyInstallation: !verifiedGenerations.contains(target))
            try peer.cancellation.validate()
            verifiedGenerations.insert(target)
            let evidence = verification.evidence
            guard evidence.target == peer.execution else { throw AuthorizationFailure("Gate Client changed.") }
            if operation == .use {
                guard try string(message, "target", max: 4096) == target,
                      let args = xpc_dictionary_get_value(message, "args"), xpc_get_type(args) == XPC_TYPE_ARRAY,
                      xpc_array_get_count(args) == evidence.arguments.count else { throw AuthorizationFailure("Command metadata mismatch.") }
                for (index, argument) in evidence.arguments.enumerated() {
                    let item = xpc_array_get_value(args, index)
                    guard xpc_get_type(item) == XPC_TYPE_STRING,
                          xpc_string_get_length(item) <= 256 * 1024,
                          let value = xpc_string_get_string_ptr(item), String(cString: value) == argument else {
                        throw AuthorizationFailure("Command metadata mismatch.")
                    }
                }
            }
            let prepared = try await approvals.prepareGitHubRequest(verification)
            try approvals.submit(operation: operation, key: key, evidence: evidence, proposed: proposed,
                                 cancellation: peer.cancellation, preparedGitHub: prepared, notify: {
                let event = xpc_dictionary_create_empty()
                xpc_dictionary_set_string(event, "event", "human-approval-required")
                xpc_connection_send_message(peer.connection, event)
            }, finish: { [approvals] result, human in
                finish(result, human, key)
                if operation == .use, evidence.arguments.starts(with: ["auth", "token"]),
                   case .success(.some(let value)) = result, !value.isEmpty {
                    approvals.recordGitHubTokenReturn(for: key)
                }
            })
        } catch { finish(.failure(error), false, nil) }
    }

    @concurrent private static func inspect(_ execution: ProcessExecution, verifyInstallation: Bool) async throws -> ExecutionEvidence.Verification {
        if verifyInstallation { try InstallationStore.validateManagedExecutable(execution.path) }
        return try ExecutionEvidence.captureVerified(pid: execution.pid, requiredTarget: execution.path)
    }

    private func string(_ message: xpc_object_t, _ key: String, max: Int) throws -> String {
        guard let value = xpc_dictionary_get_value(message, key), xpc_get_type(value) == XPC_TYPE_STRING,
              xpc_string_get_length(value) <= max, let text = xpc_string_get_string_ptr(value) else {
            throw AuthorizationFailure("Invalid gh request field: \(key).")
        }
        return String(cString: text)
    }
}
