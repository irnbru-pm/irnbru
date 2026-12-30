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
    private var signingKeys: [Int: GPGSigningReview.Key] = [:]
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
    init(authentication: ToolApprovals, appURL: URL) {
        signerPath = appURL.appendingPathComponent("Contents/MacOS/bru-gpg").path
        self.authentication = authentication
        approvals.machineAuthentication = { try await authentication.authenticate(in: $0, action: $1) }
        approvals.machineRevision = { authentication.currentRevision }
        approvals.machineTouchID = { authentication.requiresTouchID }
        do {
            if let data = try store.read("configuration") {
                guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG configuration.") }
                configuration = try JSONDecoder().decode(GPGConfiguration.self, from: data)
            }
            // Recover legacy keys and additions interrupted before metadata was published.
            let storedSlots = try credentials.names().compactMap(GPGConfiguration.slot(forAccount:))
            configuration.keyCount = max(configuration.keyCount, storedSlots.max() ?? 0)
            // Finish any deletion interrupted after publishing its configuration.
            try finishPendingDeletion()
            try migrateAutomaticSigning()
        } catch { startupError = error }
    }
    func hasSigningKey(_ slot: Int) -> Bool { configuration.containsKey(slot) }

    private func migrateAutomaticSigning() throws {
        guard configuration.migratedAutomaticSigning != true else { return }
        guard configuration.keyCount > 0 else { configuration.migratedAutomaticSigning = true; return }
        var settings = try LauncherSettings.loadUpgradingSelections()
        let original = settings
        let policyStore = VaultStore(service: "dev.mxcl.irnbru.gate-policy")
        var policies: [Int: GateConfiguration] = [:]
        for slot in 1...(configuration.hasKeyPolicies ? configuration.keyCount : 1) {
            let data = try policyStore.read(GPGConfiguration.gateID(slot))
            var policy = try data.map { try JSONDecoder().decode(GateConfiguration.self, from: $0) }
                ?? GateConfiguration(defaultAccess: .noAccess)
            policy.upgradeLauncherKeys(in: settings)
            try policy.validateGPG()
            policies[slot] = policy
        }
        configuration.launcherSlots = settings.upgradedKeys(configuration.launcherSlots)
        configuration.migrateAutomaticAssignments(into: &settings, policies: policies)
        if original != settings {
            settings.revision = UUID()
            try LauncherSettings.store.write(JSONEncoder().encode(settings), account: "settings")
        }
        configuration.launcherSlots.removeAll()
        configuration.migratedAutomaticSigning = true
        try store.write(JSONEncoder().encode(configuration), account: "configuration")
    }
    private func credential(_ slot: Int) throws -> (key: GPGCredential, revision: UUID)? {
        guard let data = try credentials.read(GPGConfiguration.account(slot)) else { return nil }
        guard data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("Oversized GPG credential.") }
        let value = try JSONDecoder().decode(CredentialValue.self, from: data)
        return try (JSONDecoder().decode(GPGCredential.self, from: Data(value.value.utf8)), value.revision)
    }

    private func signingKey(_ slot: Int) async throws -> GPGSigningReview.Key? {
        if let cached = signingKeys[slot] { return cached }
        guard let (credential, revision) = try credential(slot), !credential.privateKey.isEmpty else { return nil }
        let generation = configuration.generation
        let value: String
        if let stored = credential.fingerprint { value = stored }
        else {
            let bytes = try await GPGKeyTool.run("fingerprint", payload: Data(credential.publicKey.utf8))
            value = String(decoding: bytes, as: UTF8.self)
        }
        guard generation == configuration.generation else { throw AuthorizationFailure("GPG signing keys changed.") }
        let key = GPGSigningReview.Key(slot: slot, revision: revision, fingerprint: value)
        signingKeys[slot] = key
        return key
    }
    private func resolve(_ fingerprint: String) async throws -> Int {
        var matches: [Int] = []
        for slot in configuration.keySlots {
            if try await signingKey(slot)?.fingerprint == fingerprint { matches.append(slot) }
        }
        guard matches.count == 1 else { throw AuthorizationFailure("The requested fingerprint must match exactly one IrnBru signing key.") }
        return matches[0]
    }
    func snapshot(slot: Int) async throws -> Data {
        var presented = configuration
        presented.publicKeys = [:]
        if let startupError { throw startupError }
        var snapshot = GPGSnapshot(configuration: presented, launchers: [:])
        var storage: [Int: SecretSummary] = [:]
        for entry in try credentials.secretSummaries(accountPrefix: "BRU_GPG_PRIVATE_KEY_") {
            if let slot = GPGConfiguration.slot(forAccount: entry.name) { storage[slot] = entry }
        }
        snapshot.storage = storage
        if hasSigningKey(slot), let (key, _) = try credential(slot) {
            snapshot.configuration.publicKeys[GPGConfiguration.account(slot)] = key.publicKey
        }
        for slot in presented.keySlots {
            snapshot.fingerprints[slot] = try await signingKey(slot)?.fingerprint
        }
        let settings = try LauncherSettings.load()
        snapshot.configuration.launcherSlots = settings.launchers.compactMapValues(\.automaticSigningSlot)
        snapshot.launchers = settings.launchers.mapValues(\.name)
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
        case "delete":
            try next.removeKey(edit.slot)
            var settings = try LauncherSettings.loadUpgradingSelections()
            let assigned = settings.launchers.filter { $0.value.automaticSigningSlot == edit.slot }
            if !assigned.isEmpty {
                for id in assigned.keys { settings.launchers[id]?.automaticSigningSlot = nil }
                settings.revision = UUID()
                try LauncherSettings.store.write(JSONEncoder().encode(settings), account: "settings")
            }
        case "rename":
            try next.rename(slot: edit.slot, to: edit.name)
        case "generate", "import":
            guard edit.slot == next.keyCount + 1 else { throw AuthorizationFailure("New signing keys must use a new slot.") }
            next.keyCount = edit.slot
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
        approvals.closeApprovalWindows()
        signingKeys.removeAll()
        do { try finishPendingDeletion() }
        catch { startupError = error; throw error }
    }

    private func finishPendingDeletion() throws {
        guard let slot = configuration.pendingDeletion else { return }
        try credentials.delete(GPGConfiguration.account(slot))
        configuration.pendingDeletion = nil
        try store.write(JSONEncoder().encode(configuration), account: "configuration")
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
                if xpc_get_type(message) == XPC_TYPE_ERROR { self.approvals.disconnected(peer.cancellation) }
                else { self.handle(message, peer: peer) }
            } }
            xpc_connection_activate(event)
        } catch { xpc_connection_cancel(event) }
    }
    @concurrent private static func digest(_ payload: Data) async -> String {
        SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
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
            let payload = Data(bytes: bytes, count: xpc_data_get_length(value))
            let generation = configuration.generation, revision = authentication.currentRevision
            try validate(generation, revision)
            peer.active = true; active += 1
            Task { @MainActor in
                defer { peer.active = false; active -= 1 }
                do {
                    async let digest = Self.digest(payload)
                    let verification = try await ExecutionEvidence.inspect(peer.execution, requiredTarget: signerPath, kind: .gpg)
                    let evidence = verification.evidence
                    guard isGPGSigningInvocation(evidence.arguments) else { throw AuthorizationFailure("Invalid GPG client.") }
                    try peer.cancellation.validate()
                    let requested = try GPGConfiguration.requestedFingerprint(evidence.arguments)
                    let requestedSlot: Int?
                    if let requested { requestedSlot = try await resolve(requested) }
                    else { requestedSlot = nil }
                    @MainActor func selection() -> GPGSigningSelection {
                        let candidates = approvals.resolvedLaunchers(evidence).filter { launcher in
                            evidence.launchers.contains(launcher) || evidence.settings.launchers[launcher.requirement]?.detached == true
                        }
                        return GPGSigningSelection(requestedSlot: requestedSlot, launcherIDs: candidates.map(\.requirement), settings: evidence.settings,
                                                   defaultSlot: configuration.keySlots.first ?? 1,
                                                   suggestedLauncherID: evidence.exceedsIntermediaryLimit ? evidence.launcherBehindIntermediary?.requirement : nil)
                    }
                    let payloadDigest = await digest
                    let prepared = try await approvals.prepareRequest(verification)
                    let script = prepared.script
                    try peer.cancellation.validate()
                    let selected = selection()
                    guard hasSigningKey(selected.slot), let initial = try await signingKey(selected.slot) else {
                        throw AuthorizationFailure("Unknown GPG key.")
                    }
                    // Cache public metadata only. Legacy fingerprints may need the signed key processor.
                    var available = [GPGSigningReview.Key]()
                    if requested == nil {
                        for slot in configuration.keySlots {
                            if let key = try await signingKey(slot) { available.append(key) }
                        }
                    }
                    let review = try GPGSigningReview(configuration: configuration, initial: initial, available: available,
                        requested: requested, usesDefault: selected.usesDefault)
                    try validate(generation, revision)
                    let check = { [self] in
                        try validate(generation, revision); try peer.cancellation.validate(); try evidence.validateProcess()
                        guard selection() == selected else { throw AuthorizationFailure("GPG signing assignment changed.") }
                    }
                    try check()
                    let enrollment = ToolApprovals.IntermediaryEnrollment()
                    let value: String = try await withCheckedThrowingContinuation { continuation in
                        do {
                            try approvals.submit(operation: .use, key: initial.account, prepared: prepared, proposed: nil, cancellation: peer.cancellation, enrollment: enrollment,
                                sshContext: "Payload: \(payload.count) bytes\nSHA256: \(payloadDigest)", signingReview: review,
                                automaticSigner: selected.automaticSigner, serviceGeneration: generation,
                                validateContext: check, notify: {}, finish: { result, _ in
                                    continuation.resume(with: result.flatMap { value in value.map(Result.success) ?? .failure(AuthorizationFailure("GPG credential unavailable.")) })
                                })
                        } catch { continuation.resume(throwing: error) }
                    }
                    let approved = review.selected
                    let gateRevision = approvals.currentRevision
                    @MainActor func checkRelease() async throws {
                        let current = try await evidence.verify(seals: verification.seals)
                        let controllers = try await script.verifyControllers()
                        try check()
                        try script.validate(using: controllers)
                        try approvals.validateGPGRelease(evidence: evidence, verification: current, revision: gateRevision, key: approved.account, credentialRevision: approved.revision)
                    }
                    try await checkRelease()
                    let credential = try JSONDecoder().decode(GPGCredential.self, from: Data(value.utf8))
                    let signature = try await GPGKeyTool.run("sign", credential: credential, payload: payload)
                    try await checkRelease()
                    try enrollment.save?()
                    approvals.rememberSigningLauncher(evidence)
                    finish(.success(signature))
                } catch {
                    // A replaced credential must be rediscovered on the next invocation.
                    signingKeys.removeAll()
                    finish(.failure(error))
                }
            }
        } catch { finish(.failure(error)) }
    }
}
