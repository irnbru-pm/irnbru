import AppKit
import CProcessInfo
import IrnBruAuthorization
import IrnBruInstallation
@preconcurrency import XPC

/// Each authenticated connection serves one request from the installed native gcloud.
@MainActor final class GcloudService {
    private let approvals: ToolApprovals
    private let store = VaultStore.gcloudOAuth
    private var listener: xpc_connection_t?

    init(_ approvals: ToolApprovals) { self.approvals = approvals }

    func start() throws {
        let server = xpc_connection_create_mach_service("dev.mxcl.irnbru.gcloud-approval", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        guard xpc_connection_set_peer_code_signing_requirement(server, GcloudPackage.requirement) == 0 else {
            throw AuthorizationFailure("Cannot authenticate gcloud clients.")
        }
        listener = server
        xpc_connection_set_event_handler(server) { [weak self] event in
            MainActor.assumeIsolated { self?.accept(event) }
        }
        xpc_connection_activate(server)
    }

    func stop() {
        if let listener { xpc_connection_cancel(listener) }
        listener = nil
        approvals.cancelAll()
    }

    private func accept(_ peer: xpc_object_t) {
        guard xpc_get_type(peer) == XPC_TYPE_CONNECTION else { return }
        guard xpc_connection_get_euid(peer) == getuid(),
              let execution = try? ProcessExecution.capture(xpc_connection_get_pid(peer)) else {
            xpc_connection_cancel(peer)
            return
        }
        let cancellation = RequestCancellation()
        xpc_connection_set_target_queue(peer, .main)
        xpc_connection_set_event_handler(peer) { [weak self] message in
            MainActor.assumeIsolated {
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { cancellation.cancel(); self?.approvals.cancel(execution); return }
                guard let response = xpc_dictionary_create_reply(message) else { return }
                do {
                    guard let self, av_xpc_message_matches_execution(message, execution.pid, execution.version, execution.uid, execution.session) else {
                        throw AuthorizationFailure("The gcloud caller changed.")
                    }
                    try self.handle(message, peer: peer, response: response, execution: execution, cancellation: cancellation)
                } catch {
                    xpc_dictionary_set_bool(response, "ok", false)
                    xpc_dictionary_set_string(response, "error", error.localizedDescription)
                    xpc_connection_send_message(peer, response)
                }
            }
        }
        xpc_connection_activate(peer)
    }

    private func handle(_ message: xpc_object_t, peer: xpc_object_t, response: xpc_object_t, execution: ProcessExecution, cancellation: RequestCancellation) throws {
        func string(_ field: String, limit: Int) throws -> String {
            guard let item = xpc_dictionary_get_value(message, field), xpc_get_type(item) == XPC_TYPE_STRING,
                  xpc_string_get_length(item) <= limit, let bytes = xpc_string_get_string_ptr(item),
                  let text = String(validatingCString: bytes), text.utf8.count == xpc_string_get_length(item) else {
                throw AuthorizationFailure("Invalid gcloud request field.")
            }
            return text
        }
        let op = try string("op", limit: 16)
        let key = try string("key", limit: 492)
        let context = try JSONDecoder().decode(GcloudContext.self, from: Data(string("gcloud_context", limit: 8192).utf8))
        try context.validate(key: key)
        let evidence = try ExecutionEvidence.capture(pid: execution.pid, requiredTarget: GcloudPackage.executable, kind: .gcloud)
        guard evidence.target == execution, evidence.targetCodeHash.hexString == GcloudPackage.codeHash,
              try string("target", limit: 4096) == execution.path,
              try string("cwd", limit: 4096) == evidence.workingDirectory,
              let args = xpc_dictionary_get_value(message, "args"), xpc_get_type(args) == XPC_TYPE_ARRAY,
              xpc_array_get_count(args) == evidence.arguments.count,
              evidence.arguments.enumerated().allSatisfy({ index, argument in
                  guard let s = xpc_array_get_string(args, index) else { return false }
                  return String(validatingCString: s) == argument
              }) else { throw AuthorizationFailure("The installed gcloud invocation changed.") }
        guard ["keys", "gcloud-save", "gcloud-delete"].contains(op), approvals.isAvailable else {
            throw AuthorizationFailure("Unsupported gcloud operation or approval service busy.")
        }
        let original = try store.read(key)
        let proposed = op == "gcloud-save" ? try string("value", limit: 64 * 1024) : nil
        if let proposed { try GcloudContext.validateCredential(proposed) }
        if op != "keys" {
            guard let present = xpc_dictionary_get_value(message, "expected_present"), xpc_get_type(present) == XPC_TYPE_BOOL else {
                throw AuthorizationFailure("Missing prior gcloud credential state.")
            }
            let expected = xpc_bool_get_value(present) ? try Data(string("expected_value", limit: 64 * 1024).utf8) : nil
            guard expected == original else { throw AuthorizationFailure("The gcloud credential has changed.") }
        }
        let operation: CredentialOperation = op == "keys" ? .use : op == "gcloud-save" ? .save : .delete
        try approvals.submit(operation: operation, key: key, evidence: evidence, proposed: proposed,
            cancellation: cancellation, gcloudContext: context, performGcloud: { [store] in
                switch operation {
                case .save:
                    guard let proposed else { throw AuthorizationFailure("Missing Google OAuth credential.") }
                    try store.write(Data(proposed.utf8), account: key)
                case .delete: try store.delete(key)
                case .use:
                    guard let original else { return nil }
                    guard let value = String(data: original, encoding: .utf8) else { throw AuthorizationFailure("Invalid stored Google OAuth credential.") }
                    try GcloudContext.validateCredential(value)
                    return value
                }
                return nil
            }, validateContext: { [store] in
                guard try store.read(key) == original, try GcloudPackage.isActive() else {
                    throw AuthorizationFailure("The gcloud installation or credential changed.")
                }
            }, notify: {
                let event = xpc_dictionary_create_empty()
                xpc_dictionary_set_string(event, "event", "human-approval-required")
                xpc_connection_send_message(peer, event)
            }, finish: { result, _ in
                switch result {
                case .success(let value):
                    xpc_dictionary_set_bool(response, "ok", true)
                    if let value {
                        let secrets = xpc_dictionary_create_empty()
                        xpc_dictionary_set_string(secrets, key, value)
                        xpc_dictionary_set_value(response, "secrets", secrets)
                    } else if operation == .use { xpc_dictionary_set_bool(response, "missing", true) }
                case .failure(let error):
                    xpc_dictionary_set_bool(response, "ok", false)
                    xpc_dictionary_set_string(response, "error", error.localizedDescription)
                }
                xpc_connection_send_message(peer, response)
            })
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
