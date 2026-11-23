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
    private(set) var gates: [Int: ToolApprovals] = [:]
    private var fingerprints: [Int: String] = [:]
    var grantsChanged: (Int, [GrantSummary]) -> Void = { _, _ in }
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
    var openDetails: (Int) -> Void = { _ in }
    init(authentication: ToolApprovals, appURL: URL) {
        signerPath = appURL.appendingPathComponent("Contents/MacOS/bru-gpg").path
        self.authentication = authentication
        do {
            if let data = try store.read("configuration") {
                guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG configuration.") }
                configuration = try JSONDecoder().decode(GPGConfiguration.self, from: data)
            }
            // Recover legacy keys and additions interrupted before metadata was published.
            let storedSlots = try credentials.names().compactMap(GPGConfiguration.slot(forAccount:))
            configuration.keyCount = max(configuration.keyCount, storedSlots.max() ?? 0)
            try migratePolicies()
            loadGates()
        } catch { startupError = error }
    }
    private func migratePolicies() throws {
        guard !configuration.hasKeyPolicies else { return }
        if configuration.keyCount == 0 { configuration.hasKeyPolicies = true; return }
        let policies = VaultStore(service: "dev.mxcl.irnbru.gate-policy")
        let legacy = try policies.read("gpg").map { try JSONDecoder().decode(GateConfiguration.self, from: $0) }
            ?? GateConfiguration(defaultAccess: .noAccess)
        var settings = try LauncherSettings.load()
        let original = settings
        for (id, slot) in configuration.launcherSlots where slot != 1 {
            if var prefs = settings.launchers[id] {
                prefs.listedTools = prefs.toolReferences.subtracting(["gpg"]).union([GPGConfiguration.gateID(slot)])
                settings.launchers[id] = prefs
            }
        }
        // Publish secondary gates first so a retry can always recover from the primary.
        for index in (0..<max(1, configuration.keyCount)).reversed() {
            let slot = index + 1
            let id = GPGConfiguration.gateID(slot)
            if slot != 1, try policies.read(id) != nil { continue }
            let scoped = configuration.migratedPolicy(for: slot, legacy: legacy, listed: Set(settings.launchers.keys))
            try scoped.validate()
            try scoped.validateGPG()
            try policies.write(JSONEncoder().encode(scoped), account: id)
        }
        if settings != original {
            settings.revision = UUID()
            try LauncherSettings.store.write(JSONEncoder().encode(settings), account: "settings")
        }
        configuration.hasKeyPolicies = true
        configuration.launcherSlots.removeAll()
        try store.write(JSONEncoder().encode(configuration), account: "configuration")
    }
    private func loadGates() {
        for index in 0..<max(1, configuration.keyCount) where gates[index + 1] == nil {
            let slot = index + 1
            let gate = ToolApprovals(tool: .gpg, gpgSlot: slot)
            gate.machineAuthentication = { [authentication] in try await authentication.authenticate() }
            gate.machineRevision = { [authentication] in authentication.currentRevision }
            gate.machineTouchID = { [authentication] in authentication.requiresTouchID }
            gate.openDetails = { [weak self] in self?.openDetails(slot) }
            gate.grantsChanged = { [weak self] grants in self?.grantsChanged(slot, grants) }
            gates[slot] = gate
        }
    }
    private func memberships(_ settings: LauncherSettings) throws -> [Int: Set<String>] {
        guard gates.values.allSatisfy(\.isAvailable) else { throw AuthorizationFailure("GPG key policy unavailable.") }
        return gates.mapValues { gate in
            Set(gate.policy.launchers.keys).union(settings.launchers.compactMap { $0.value.toolReferences.contains(gate.gateID) ? $0.key : nil })
        }
    }
    private func credential(_ slot: Int) throws -> GPGCredential? {
        guard let data = try credentials.read(GPGConfiguration.account(slot)) else { return nil }
        guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG credential.") }
        let value = try JSONDecoder().decode(CredentialValue.self, from: data)
        return try JSONDecoder().decode(GPGCredential.self, from: Data(value.value.utf8))
    }
    private func fingerprint(_ slot: Int) async throws -> String? {
        if let cached = fingerprints[slot] { return cached }
        guard let credential = try credential(slot) else { return nil }
        let generation = configuration.generation
        let value: String
        if let stored = credential.fingerprint { value = stored }
        else {
            let bytes = try await GPGKeyTool.run("fingerprint", payload: Data(credential.publicKey.utf8))
            value = String(decoding: bytes, as: UTF8.self)
        }
        guard generation == configuration.generation else { throw AuthorizationFailure("GPG signing keys changed.") }
        fingerprints[slot] = value
        return value
    }
    private func resolve(_ fingerprint: String) async throws -> Int {
        var matches: [Int] = []
        for slot in gates.keys.sorted() {
            if try await self.fingerprint(slot) == fingerprint { matches.append(slot) }
        }
        guard matches.count == 1 else { throw AuthorizationFailure("The requested fingerprint must match exactly one IrnBru signing key.") }
        return matches[0]
    }
    func snapshot(slot: Int) async throws -> Data {
        var presented = configuration
        presented.publicKeys = [:]
        if let startupError { throw startupError }
        var snapshot = GPGSnapshot(configuration: presented, launchers: [:], error: nil)
        if slot >= 1, slot <= configuration.keyCount, let key = try credential(slot) {
            snapshot.configuration.publicKeys[GPGConfiguration.account(slot)] = key.publicKey
            snapshot.fingerprint = try await fingerprint(slot)
        }
        snapshot.launcherCounts = try memberships(LauncherSettings.load()).mapValues(\.count)
        guard configuration.generation == presented.generation else { throw AuthorizationFailure("GPG settings changed.") }
        return try JSONEncoder().encode(snapshot)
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
            credential.fingerprint = String(decoding: try await GPGKeyTool.run("fingerprint", payload: publicData), as: UTF8.self)
            try validate(edit.generation, revision)
            let encoded = try JSONEncoder().encode(credential)
            try credentials.write(JSONEncoder().encode(CredentialValue(value: String(decoding: encoded, as: UTF8.self))), account: key)
        default: throw AuthorizationFailure("Unknown GPG action.")
        }
        try validate(edit.generation, revision)
        next.generation = UUID()
        do { try store.write(JSONEncoder().encode(next), account: "configuration") }
        catch { startupError = error; throw error } // fail closed after a partial metadata publication
        configuration = next
        fingerprints.removeAll()
        loadGates()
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
    func stop() { stopped = true; if let listener { xpc_connection_cancel(listener) }; gates.values.forEach { $0.cancelAll() } }
    private func accept(_ event: xpc_object_t) {
        guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
        do {
            let peer = try GPGPeer(event)
            xpc_connection_set_target_queue(event, .main)
            xpc_connection_set_event_handler(event) { [weak self] message in MainActor.assumeIsolated {
                guard let self else { return }
                if xpc_get_type(message) == XPC_TYPE_ERROR { peer.cancellation.cancel(); self.gates.values.forEach { $0.cancel(peer.execution) } }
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
            let requested = try GPGConfiguration.requestedFingerprint(evidence.arguments)
            peer.active = true; active += 1
            Task { @MainActor in
                defer { peer.active = false; active -= 1 }
                do {
                    let slot: Int
                    if let requested { slot = try await resolve(requested) }
                    else {
                        slot = GPGConfiguration.firstMatchingSlot(requirements: evidence.launchers.map(\.requirement),
                            memberships: try memberships(evidence.settings))
                    }
                    try validate(generation, revision)
                    guard let approvals = gates[slot] else { throw AuthorizationFailure("Unknown GPG key.") }
                    let key = GPGConfiguration.account(slot)
                    let check = { [self] in
                        try validate(generation, revision); try peer.cancellation.validate(); try evidence.validate(); try script.validate()
                        if requested == nil {
                            let selected = GPGConfiguration.firstMatchingSlot(requirements: evidence.launchers.map(\.requirement),
                                memberships: try memberships(evidence.settings))
                            guard selected == slot else { throw AuthorizationFailure("GPG launcher policies changed during signing.") }
                        }
                    }
                    let digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
                    var signingKey = key
                    var keyRevision: UUID?
                    let value: String = try await withCheckedThrowingContinuation { continuation in
                        do {
                            try approvals.submit(operation: .use, key: key, evidence: evidence, proposed: nil, cancellation: peer.cancellation,
                                sshContext: "Signing key: \(configuration.displayName(for: slot))\nPayload: \(payload.count) bytes\nSHA256: \(digest)", signingKeyName: configuration.displayName(for: slot),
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
