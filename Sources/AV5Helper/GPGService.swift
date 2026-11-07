import Foundation
import CryptoKit
@preconcurrency import XPC
import AV5Authorization
import CProcessInfo

private final class GPGPeer: @unchecked Sendable {
    let connection: xpc_connection_t
    let execution: ProcessExecution
    let cancellation = RequestCancellation()
    var active = false // main queue only; one outstanding request per connection
    init(_ connection: xpc_connection_t) throws {
        self.connection = connection
        execution = try ProcessExecution.capture(xpc_connection_get_pid(connection))
        guard execution.uid == getuid(), xpc_connection_get_euid(connection) == getuid() else { throw AuthorizationFailure("Wrong user session.") }
    }
}

@MainActor final class GPGService {
    let approvals = ToolApprovals(tool: .gpg)
    private let authentication: ToolApprovals
    private let store = VaultStore(service: "com.automicvault.av5.gpg-configuration")
    private let credentials = VaultStore()
    private var configuration = GPGConfiguration()
    private var listener: xpc_connection_t?
    private var startupError: Error?
    private var stopped = false
    private var mutating = false
    private var active = 0
    var openDetails: () -> Void = {}
    init(authentication: ToolApprovals) {
        self.authentication = authentication
        approvals.machineAuthentication = { try await authentication.authenticate() }
        approvals.machineRevision = { authentication.currentRevision }
        approvals.machineTouchID = { authentication.requiresTouchID }
        approvals.openDetails = { [weak self] in self?.openDetails() }
        do {
            if let data = try store.read("configuration") {
                guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG configuration.") }
                configuration = try JSONDecoder().decode(GPGConfiguration.self, from: data)
            }
        } catch { startupError = error }
    }
    func snapshot() throws -> Data {
        var presented = configuration
        presented.publicKeys = [:]
        for key in ["AV_GPG_PRIVATE_KEY", "AV_GPG_AGENT_PRIVATE_KEY"] {
            if let data = try credentials.read(key) {
                guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG credential.") }
                let value = try JSONDecoder().decode(CredentialValue.self, from: data)
                let credential = try JSONDecoder().decode(GPGCredential.self, from: Data(value.value.utf8))
                presented.publicKeys[key] = credential.publicKey
            }
        }
        return try JSONEncoder().encode(GPGSnapshot(configuration: presented, launchers: approvals.launcherNames, error: startupError?.localizedDescription))
    }
    func change(_ data: Data) async throws {
        if let startupError { throw startupError }
        guard !stopped, !mutating, data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("GPG settings are unavailable or busy.") }
        let edit = try JSONDecoder().decode(GPGEdit.self, from: data)
        let revision = authentication.currentRevision
        try validate(edit.generation, revision)
        mutating = true; defer { mutating = false }
        try await authentication.authenticate()
        try validate(edit.generation, revision)
        var next = configuration
        let key = edit.alternate ? "AV_GPG_AGENT_PRIVATE_KEY" : "AV_GPG_PRIVATE_KEY"
        switch edit.action {
        case "launcher":
            guard let launcher = edit.launcher, approvals.launcherNames[launcher] != nil || next.alternateLaunchers.contains(launcher) else { throw AuthorizationFailure("Unknown Verified Launcher.") }
            if edit.alternate { next.alternateLaunchers.insert(launcher) } else { next.alternateLaunchers.remove(launcher) }
        case "generate", "import":
            var credential: GPGCredential
            if edit.action == "generate" {
                let generated = try await GPGKeyTool.run("generate", name: edit.name, email: edit.email)
                guard let text = String(data: generated, encoding: .utf8) else { throw AuthorizationFailure("Invalid generated key.") }
                credential = GPGCredential(privateKey: text)
            } else {
                guard let supplied = edit.credential, supplied.privateKey.utf8.count <= 1024 * 1024,
                      supplied.passphrase.utf8.count <= 16384 else { throw AuthorizationFailure("Invalid private key.") }
                credential = supplied
            }
            let publicData = try await GPGKeyTool.run("public", credential: credential)
            guard let publicKey = String(data: publicData, encoding: .utf8) else { throw AuthorizationFailure("Invalid public key.") }
            try validate(edit.generation, revision)
            // One atomic Keychain value keeps the key and its passphrase together.
            credential.publicKey = publicKey
            let encoded = try JSONEncoder().encode(credential)
            try credentials.write(JSONEncoder().encode(CredentialValue(value: String(decoding: encoded, as: UTF8.self))), account: key)
        default: throw AuthorizationFailure("Unknown GPG action.")
        }
        try validate(edit.generation, revision)
        next.generation = UUID()
        do { try store.write(JSONEncoder().encode(next), account: "configuration") }
        catch { startupError = error; throw error } // fail closed after a partial metadata publication
        configuration = next
    }
    private func validate(_ generation: UUID, _ revision: UUID) throws {
        if let startupError { throw startupError }
        guard !stopped, generation == configuration.generation, revision == authentication.currentRevision else { throw AuthorizationFailure("GPG settings or authentication changed.") }
    }
    func start() throws {
        let listener = xpc_connection_create_mach_service("com.automicvault.av5.gpg", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.gpg\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
        guard xpc_connection_set_peer_code_signing_requirement(listener, requirement) == 0 else { throw AuthorizationFailure("Cannot set GPG peer requirement.") }
        self.listener = listener
        xpc_connection_set_event_handler(listener) { [weak self] event in MainActor.assumeIsolated { self?.accept(event) } }
        xpc_connection_activate(listener)
    }
    func stop() { stopped = true; if let listener { xpc_connection_cancel(listener) }; approvals.cancelAll() }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try GPGPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in MainActor.assumeIsolated {
                guard let self else { return }
                if xpc_get_type(message) == XPC_TYPE_ERROR { peer.cancellation.cancel(); self.approvals.cancel(peer.execution) }
                else { self.handle(message, peer: peer) }
            } }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    private func handle(_ message: xpc_object_t, peer: GPGPeer) {
        guard xpc_get_type(message) == XPC_TYPE_DICTIONARY, let response = xpc_dictionary_create_reply(message) else { return }
        let finish: (Result<Data, Error>) -> Void = { result in
            switch result {
            case .success(let signature):
                xpc_dictionary_set_bool(response, "ok", true)
                signature.withUnsafeBytes { xpc_dictionary_set_data(response, "signature", $0.baseAddress, $0.count) }
            case .failure(let error): xpc_dictionary_set_string(response, "error", error.localizedDescription)
            }
            xpc_connection_send_message(peer.connection, response)
        }
        do {
            guard !peer.active, active < 8,
                  av_xpc_message_matches_execution(message, peer.execution.pid, peer.execution.version, peer.execution.uid, peer.execution.session),
                  let value = xpc_dictionary_get_value(message, "payload"), xpc_get_type(value) == XPC_TYPE_DATA,
                  xpc_data_get_length(value) <= 16 * 1024 * 1024,
                  let bytes = xpc_data_get_bytes_ptr(value) else { throw AuthorizationFailure("Invalid or excessive GPG request.") }
            let expected = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/av-gpg").path
            let evidence = try ExecutionEvidence.capture(pid: peer.execution.pid, requiredTarget: expected, kind: .gpg)
            guard evidence.target == peer.execution, isGPGSigningInvocation(evidence.arguments) else { throw AuthorizationFailure("Invalid GPG client.") }
            let payload = Data(bytes: bytes, count: xpc_data_get_length(value))
            let generation = configuration.generation, revision = authentication.currentRevision
            let script = try BlessingService.shared.context(for: evidence)
            try validate(generation, revision)
            let key = configuration.key(for: evidence.launchers.map(\.requirement))
            peer.active = true; active += 1
            Task { @MainActor in
                defer { peer.active = false; active -= 1 }
                do {
                    let check = { [self] in
                        try validate(generation, revision); try peer.cancellation.validate(); try evidence.validate(); try script.validate()
                    }
                    let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                    let value: String = try await withCheckedThrowingContinuation { continuation in
                        do {
                            try approvals.submit(operation: .use, key: key, evidence: evidence, proposed: nil, cancellation: peer.cancellation,
                                sshContext: "GPG credential: \(key == "AV_GPG_PRIVATE_KEY" ? "Default" : "Alternate")\nPayload: \(payload.count) bytes\nSHA256: \(digest)", validateContext: check, notify: {}, finish: { result, _ in
                                    continuation.resume(with: result.flatMap { value in value.map(Result.success) ?? .failure(AuthorizationFailure("GPG credential unavailable.")) })
                                })
                        } catch { continuation.resume(throwing: error) }
                    }
                    try check()
                    let gateRevision = approvals.currentRevision, keyRevision = try approvals.credentialRevision(key)
                    let credential = try JSONDecoder().decode(GPGCredential.self, from: Data(value.utf8))
                    let signature = try await GPGKeyTool.run("sign", credential: credential, payload: payload)
                    try check()
                    try approvals.validateGPGRelease(evidence: evidence, revision: gateRevision, key: key, credentialRevision: keyRevision)
                    finish(.success(signature))
                } catch { finish(.failure(error)) }
            }
        } catch { finish(.failure(error)) }
    }
}
