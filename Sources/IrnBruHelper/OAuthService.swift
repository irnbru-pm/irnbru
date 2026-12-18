import AppKit
import CProcessInfo
import IrnBruAuthorization
import IrnBruInstallation
@preconcurrency import XPC

/// Each authenticated connection serves one request from an installed OAuth CLI.
@MainActor final class OAuthService {
    private let approvals: ToolApprovals
    private let store: VaultStore
    private let package: SignedCLIPackage
    private var listener: xpc_connection_t?

    init(_ approvals: ToolApprovals, package: SignedCLIPackage) {
        self.approvals = approvals
        self.package = package
        guard let service = approvals.tool.oauthService else { preconditionFailure("Missing OAuth credential service") }
        store = service.store
    }

    func start() throws {
        let server = xpc_connection_create_mach_service("dev.mxcl.irnbru.\(package.rawValue)-approval", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        guard xpc_connection_set_peer_code_signing_requirement(server, package.requirement) == 0 else {
            throw AuthorizationFailure("Cannot authenticate \(package.rawValue) clients.")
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
                guard xpc_get_type(message) == XPC_TYPE_DICTIONARY else { self?.approvals.disconnected(cancellation); return }
                guard let response = xpc_dictionary_create_reply(message) else { return }
                Task { @MainActor in
                    do {
                        guard let self, av_xpc_message_matches_execution(message, execution.pid, execution.version, execution.uid, execution.session) else {
                            throw AuthorizationFailure("The OAuth caller changed.")
                        }
                        if self.package != .gcloud {
                            try await self.handleFramed(message, peer: peer, response: response, execution: execution, cancellation: cancellation)
                            return
                        }
                        try await self.handle(message, peer: peer, response: response, execution: execution, cancellation: cancellation)
                    } catch {
                        if let self, self.package != .gcloud {
                            self.replyFramed(["ok": false, "error": error.localizedDescription], peer: peer, response: response)
                            return
                        }
                        xpc_dictionary_set_bool(response, "ok", false)
                        xpc_dictionary_set_string(response, "error", error.localizedDescription)
                        xpc_connection_send_message(peer, response)
                    }
                }
            }
        }
        xpc_connection_activate(peer)
    }

    struct FramedMessage: Decodable {
        let op: CredentialOperation
        let expected: String?
        let value: String?
    }

    private func replyFramed(_ fields: [String: Any], peer: xpc_connection_t, response: xpc_object_t) {
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { xpc_connection_cancel(peer); return }
        data.withUnsafeBytes { xpc_dictionary_set_data(response, "response", $0.baseAddress, $0.count) }
        xpc_connection_send_message(peer, response)
    }

    @concurrent private static func inspect(_ execution: ProcessExecution, package: SignedCLIPackage) async throws -> ExecutionEvidence.Verification {
        guard let target = ManagedTarget(rawValue: package.rawValue), execution.path == (try package.executable) else {
            throw AuthorizationFailure("The managed installation changed.")
        }
        return try ExecutionEvidence.captureVerified(peer: execution, kind: target)
    }

    private func prepare(_ execution: ProcessExecution, cancellation: RequestCancellation) async throws -> ToolApprovals.PreparedRequest {
        try cancellation.validate()
        let verification = try await Self.inspect(execution, package: package)
        try cancellation.validate()
        let prepared = try await approvals.prepareRequest(verification)
        try cancellation.validate()
        guard approvals.isAvailable, try package.isActive(executable: execution.path, codeHash: verification.evidence.targetCodeHash.hexString) else { throw AuthorizationFailure("The managed installation changed.") }
        return prepared
    }

    private func handleFramed(_ message: xpc_object_t, peer: xpc_connection_t, response: xpc_object_t, execution: ProcessExecution, cancellation: RequestCancellation) async throws {
        var count = 0
        guard let bytes = xpc_dictionary_get_data(message, "request", &count), (1...262144).contains(count), approvals.isAvailable else {
            throw AuthorizationFailure("Invalid credential request or approval service unavailable.")
        }
        let data = Data(bytes: bytes, count: count)
        if package == .keyring {
            try await handleKeyring(data, peer: peer, response: response, execution: execution, cancellation: cancellation)
            return
        }
        let cf = package == .cf ? try JSONDecoder().decode(CloudflareContext.self, from: data) : nil
        let fly = package == .fly ? try JSONDecoder().decode(FlyContext.self, from: data) : nil
        let cloud = approvals.tool.usesCloudSession ? try JSONDecoder().decode(CloudSessionContext.self, from: data) : nil
        let request = try JSONDecoder().decode(FramedMessage.self, from: data)
        let prepared = try await prepare(execution, cancellation: cancellation)
        let evidence = prepared.evidence
        try cf?.validate(arguments: evidence.arguments)
        try fly?.validate(request.op, arguments: evidence.arguments)
        let cloudKey = try cloud?.key(for: approvals.tool)
        guard let key = cloudKey ?? cf?.key ?? fly?.key else { throw AuthorizationFailure("Unknown credential profile.") }
        let original = try store.read(key)
        // Interactive login submits a newly issued session without reading the previous secret.
        // Replacement still requires approval and the original is rechecked at commit.
        let newLogin = request.op == .save && fly?.app == nil && ["flyctl auth login", "flyctl auth signup"].contains(fly?.command ?? "")
        if (cf != nil || fly?.app == nil), request.op != .use, !newLogin {
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any], dict.keys.contains("expected"),
                  request.expected.map({ Data($0.utf8) }) == original else { throw AuthorizationFailure("The saved credential changed.") }
        }
        let validateValue: (String) throws -> Void
        if cloud != nil {
            validateValue = { value in
                guard value.utf8.count <= 65536, (try JSONSerialization.jsonObject(with: Data(value.utf8))) is [String: Any] else {
                    throw AuthorizationFailure("Invalid cloud credential record.")
                }
            }
        } else if package == .fly { validateValue = { try FlyContext.validateToken($0) } }
        else { validateValue = { try CloudflareContext.validateCredential($0) } }
        if let proposed = request.value { try validateValue(proposed) }
        try approvals.submit(operation: request.op, key: key, prepared: prepared, proposed: request.value,
            cancellation: cancellation, cfContext: cf, flyContext: fly, cloudContext: cloud, sessionRecord: original, performOAuth: { [store] in
                switch request.op {
                case .use:
                    guard let original else { return nil }
                    guard let value = String(data: original, encoding: .utf8) else { throw AuthorizationFailure("Invalid stored credential.") }
                    try validateValue(value)
                    return value
                case .save:
                    guard let value = request.value else { throw AuthorizationFailure("Missing credential.") }
                    try store.write(Data(value.utf8), account: key)
                case .delete: try store.delete(key)
                }
                return nil
            }, validateContext: { [store, package] in
                guard try store.read(key) == original, try package.executable == execution.path else { throw AuthorizationFailure("The credential or installation changed.") }
            }, notify: {
                let event = xpc_dictionary_create_empty()
                xpc_dictionary_set_bool(event, "review", true)
                xpc_connection_send_message(peer, event)
            }, finish: { result, _ in
                switch result {
                case .success(let value): self.replyFramed(["ok": true, "value": value as Any? ?? NSNull()], peer: peer, response: response)
                case .failure(let error): self.replyFramed(["ok": false, "error": error.localizedDescription], peer: peer, response: response)
                }
            })
    }

    private struct KeyringMessage: Decodable {
        let version: Int
        let op: CredentialOperation
        let service: String
        let account: String
        let value: String?
    }

    private func handleKeyring(_ data: Data, peer: xpc_connection_t, response: xpc_object_t,
                               execution: ProcessExecution, cancellation: RequestCancellation) async throws {
        let message = try JSONDecoder().decode(KeyringMessage.self, from: data)
        guard message.version == 1, let entry = KeyringEntry(service: message.service, account: message.account) else {
            throw AuthorizationFailure("Invalid keyring protocol version or entry.")
        }
        let prepared = try await prepare(execution, cancellation: cancellation)
        let evidence = prepared.evidence
        guard entry.matches(message.op, arguments: evidence.arguments) else {
            throw AuthorizationFailure("Keyring request differs from the active signed invocation.")
        }
        let original = try store.read(entry.key)
        try approvals.submit(operation: message.op, key: entry.key, prepared: prepared, proposed: message.value,
            cancellation: cancellation, performOAuth: { [store] in
                switch message.op {
                case .use: return try original.map { try JSONDecoder().decode(CredentialValue.self, from: $0).value }
                case .save:
                    guard let value = message.value else { throw AuthorizationFailure("Missing value.") }
                    try store.write(JSONEncoder().encode(CredentialValue(value: value)), account: entry.key)
                case .delete:
                    guard original != nil else { throw AuthorizationFailure("Keyring entry does not exist.") }
                    try store.delete(entry.key)
                }
                return nil
            }, validateContext: { [store, package] in
                guard try package.executable == execution.path, try store.read(entry.key) == original else {
                    throw AuthorizationFailure("Keyring entry or installation changed.")
                }
            }, notify: {
                let event = xpc_dictionary_create_empty()
                xpc_dictionary_set_bool(event, "review", true)
                xpc_connection_send_message(peer, event)
            }, finish: { result, _ in
                switch result {
                case .success(let value): self.replyFramed(["ok": true, "value": value as Any? ?? NSNull()], peer: peer, response: response)
                case .failure(let error): self.replyFramed(["ok": false, "error": error.localizedDescription], peer: peer, response: response)
                }
            })
    }

    private func handle(_ message: xpc_object_t, peer: xpc_object_t, response: xpc_object_t, execution: ProcessExecution, cancellation: RequestCancellation) async throws {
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
        let prepared = try await prepare(execution, cancellation: cancellation)
        let evidence = prepared.evidence
        guard try string("target", limit: 4096) == execution.path,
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
        try approvals.submit(operation: operation, key: key, prepared: prepared, proposed: proposed,
            cancellation: cancellation, gcloudContext: context, sessionRecord: original, performOAuth: { [store] in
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
                guard try store.read(key) == original, try SignedCLIPackage.gcloud.executable == execution.path else {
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
