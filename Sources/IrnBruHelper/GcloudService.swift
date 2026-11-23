import AppKit
import CProcessInfo
import IrnBruAuthorization
import IrnBruInstallation
@preconcurrency import XPC

/// Each authenticated connection serves one request from the installed native gcloud.
@MainActor final class GcloudService {
    private let approvals: ToolApprovals
    private let store = VaultStore(service: "dev.mxcl.irnbru.gcloud-oauth")
    private var listener: xpc_connection_t?
    private var reviewing = false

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
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { cancellation.cancel(); return }
                guard let response = xpc_dictionary_create_reply(message) else { return }
                Task { @MainActor in
                    do {
                        guard let self, av_xpc_message_matches_execution(message, execution.pid, execution.version, execution.uid, execution.session) else {
                            throw AuthorizationFailure("The gcloud caller changed.")
                        }
                        try await self.handle(message, response: response, execution: execution, cancellation: cancellation)
                        xpc_dictionary_set_bool(response, "ok", true)
                    } catch {
                        xpc_dictionary_set_bool(response, "ok", false)
                        xpc_dictionary_set_string(response, "error", error.localizedDescription)
                    }
                    xpc_connection_send_message(peer, response)
                }
            }
        }
        xpc_connection_activate(peer)
    }

    private func handle(_ message: xpc_object_t, response: xpc_object_t, execution: ProcessExecution, cancellation: RequestCancellation) async throws {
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
        guard ["keys", "gcloud-save", "gcloud-delete"].contains(op), !reviewing, approvals.isAvailable else {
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
        let revision = approvals.currentRevision
        let expires = ContinuousClock.now.advanced(by: .seconds(120))
        func validate() throws {
            try cancellation.validate()
            try evidence.validate()
            guard listener != nil, approvals.isAvailable, approvals.currentRevision == revision, ContinuousClock.now < expires,
                  try store.read(key) == original, try GcloudPackage.isActive() else {
                throw AuthorizationFailure("The gcloud request expired or its installation or credential changed.")
            }
        }
        try validate()
        reviewing = true
        defer { reviewing = false }
        let revoking = evidence.arguments.starts(with: ["auth", "revoke"])
        let action = op == "keys" ? (revoking ? "Use to revoke" : "Use") : op == "gcloud-save" ? "Save" : "Remove"
        let alert = NSAlert()
        alert.messageText = "\(action) Google Cloud credential?"
        alert.informativeText = [
            "Account: \(context.account)", "Project: \(context.project ?? "default")",
            "Billing project: \(context.billing_project ?? "default")",
            "Command: gcloud " + redactedAuthorizationArguments(tool: "gcloud", arguments: evidence.arguments).joined(separator: " "),
            "Directory: " + evidence.workingDirectory,
            "Launcher: " + (evidence.launchers.first?.name ?? "Unrecognized"),
        ].joined(separator: "\n")
        alert.addButton(withTitle: "Deny")
        alert.addButton(withTitle: "\(action) Once")
        let timeout = Timer(timeInterval: 0.25, repeats: true) { _ in
            MainActor.assumeIsolated {
                if NSApp.modalWindow === alert.window,
                   (ContinuousClock.now >= expires || (try? cancellation.validate()) == nil) { NSApp.abortModal() }
            }
        }
        RunLoop.main.add(timeout, forMode: .modalPanel)
        defer { timeout.invalidate(); alert.window.orderOut(nil) }
        let decision = await PackageReview.present(alert, willPresent: {}, isCurrent: { (try? validate()) != nil })
        guard decision == .alertSecondButtonReturn else { throw AuthorizationFailure("Google Cloud credential request denied.") }
        try await approvals.authenticate()
        try validate()
        if let proposed { try store.write(Data(proposed.utf8), account: key) }
        else if op == "gcloud-delete" { try store.delete(key) }
        else if let original {
            guard let value = String(data: original, encoding: .utf8) else { throw AuthorizationFailure("Invalid stored gcloud credential.") }
            try GcloudContext.validateCredential(value)
            let secrets = xpc_dictionary_create_empty()
            xpc_dictionary_set_string(secrets, key, value)
            xpc_dictionary_set_value(response, "secrets", secrets)
        } else { xpc_dictionary_set_bool(response, "missing", true) }
        ApprovalCounts.shared.record(.manualApproval)
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
