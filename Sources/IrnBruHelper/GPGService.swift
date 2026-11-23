import Foundation
import CryptoKit
@preconcurrency import XPC
import IrnBruAuthorization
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
    private let signerPath: String
    private let authentication: ToolApprovals
    private let store = VaultStore(service: "dev.mxcl.irnbru.gpg-configuration")
    private let credentials = VaultStore()
    private var configuration = GPGConfiguration()
    private var listener: xpc_connection_t?
    private var startupError: Error?
    private var stopped = false
    private var mutating = false
    private var active = 0
    var openDetails: () -> Void = {}
    init(authentication: ToolApprovals, appURL: URL) {
        signerPath = appURL.appendingPathComponent("Contents/MacOS/bru-gpg").path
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
            // Recover legacy keys and additions interrupted before metadata was published.
            let storedSlots = try credentials.names().compactMap(GPGConfiguration.slot(forAccount:))
            configuration.keyCount = max(configuration.keyCount, storedSlots.max() ?? 0)
        } catch { startupError = error }
    }
    private func knownLaunchers() throws -> [String: String] {
        let settings = try LauncherSettings.load()
        var names = approvals.launcherNames
        for id in approvals.policy.launchers.keys { names[id] = names[id] ?? id }
        for (id, launcher) in settings.launchers where launcher.toolReferences.contains(approvals.gateID) {
            names[id] = launcher.name
        }
        return names
    }
    func snapshot(slot: Int) throws -> Data {
        var presented = configuration
        presented.publicKeys = [:]
        if slot >= 1 && slot <= configuration.keyCount {
            let key = GPGConfiguration.account(slot)
            if let data = try credentials.read(key) {
                guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG credential.") }
                let value = try JSONDecoder().decode(CredentialValue.self, from: data)
                let credential = try JSONDecoder().decode(GPGCredential.self, from: Data(value.value.utf8))
                presented.publicKeys[key] = credential.publicKey
            }
        }
        return try JSONEncoder().encode(GPGSnapshot(configuration: presented, launchers: try knownLaunchers(), error: startupError?.localizedDescription))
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
        guard edit.slot >= 1, edit.slot <= next.keyCount + 1 else { throw AuthorizationFailure("Invalid GPG key slot.") }
        let key = GPGConfiguration.account(edit.slot)
        switch edit.action {
        case "rename":
            try next.rename(slot: edit.slot, to: edit.name)
        case "launcher":
            guard edit.slot <= next.keyCount, let launcher = edit.launcher, try knownLaunchers()[launcher] != nil || next.launcherSlots[launcher] != nil else { throw AuthorizationFailure("Unknown Verified Launcher.") }
            next.launcherSlots[launcher] = edit.slot
        case "generate", "import":
            next.keyCount = max(next.keyCount, edit.slot)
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
        let listener = xpc_connection_create_mach_service("dev.mxcl.irnbru.gpg", .main, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER))
        let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gpg\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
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
            let evidence = try ExecutionEvidence.capture(pid: peer.execution.pid, requiredTarget: signerPath, kind: .gpg)
            guard evidence.target == peer.execution, isGPGSigningInvocation(evidence.arguments) else { throw AuthorizationFailure("Invalid GPG client.") }
            let payload = Data(bytes: bytes, count: xpc_data_get_length(value))
            let generation = configuration.generation, revision = authentication.currentRevision
            let script = try BlessingService.shared.context(for: evidence)
            try validate(generation, revision)
            let slot = configuration.slot(for: evidence.launchers.map(\.requirement))
            let key = GPGConfiguration.account(slot)
            peer.active = true; active += 1
            Task { @MainActor in
                defer { peer.active = false; active -= 1 }
                do {
                    let check = { [self] in
                        try validate(generation, revision); try peer.cancellation.validate(); try evidence.validate(); try script.validate()
                    }
                    let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                    var signingKey = key
                    var keyRevision: UUID?
                    let keyNames = (0..<configuration.keyCount).map { configuration.displayName(for: $0 + 1) }
                    let value: String = try await withCheckedThrowingContinuation { continuation in
                        do {
                            try approvals.submit(operation: .use, key: key, evidence: evidence, proposed: nil, cancellation: peer.cancellation,
                                sshContext: "Payload: \(payload.count) bytes\nSHA256: \(digest)", gpgKeys: keyNames,
                                signingCredential: { signingKey = $0; keyRevision = $1 }, validateContext: check, notify: {}, finish: { result, _ in
                                    continuation.resume(with: result.flatMap { value in value.map(Result.success) ?? .failure(AuthorizationFailure("GPG credential unavailable.")) })
                                })
                        } catch { continuation.resume(throwing: error) }
                    }
                    try check()
                    let gateRevision = approvals.currentRevision
                    let credential = try JSONDecoder().decode(GPGCredential.self, from: Data(value.utf8))
                    let signature = try await GPGKeyTool.run("sign", credential: credential, payload: payload)
                    try check()
                    try approvals.validateGPGRelease(evidence: evidence, revision: gateRevision, key: signingKey, credentialRevision: keyRevision)
                    finish(.success(signature))
                } catch { finish(.failure(error)) }
            }
        } catch { finish(.failure(error)) }
    }
}
