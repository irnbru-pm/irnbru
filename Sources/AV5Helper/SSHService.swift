import Foundation
import AV5Authorization

@MainActor final class SSHService {
    private let store = VaultStore(service: sshAgentConfigurationService)
    private let credentials = VaultStore()
    private let authentication: ToolApprovals
    private var configuration = SSHAgentConfiguration()
    private var gates: [String: ToolApprovals] = [:]
    private var socket: SSHSocket?
    private var failure: String?
    private var startupFailure: Error?
    private var mutating = false
    private var stopped = false
    var openDetails: () -> Void = {}
    let socketPath = NSHomeDirectory() + "/.local/share/automic-vault5/ssh-agent.sock"

    init(authentication: ToolApprovals) {
        self.authentication = authentication
        do {
            if let data = try store.read("configuration") { configuration = try JSONDecoder().decode(SSHAgentConfiguration.self, from: data) }
            rebuildGates()
            if configuration.enabled { try start() }
        } catch { startupFailure = error; failure = error.localizedDescription }
    }
    func snapshot() throws -> Data {
        try JSONEncoder().encode(SSHAgentSnapshot(configuration: configuration, socketPath: socketPath, error: failure))
    }
    func gate(_ id: String) throws -> ToolApprovals {
        guard let gate = gates[id], !stopped else { throw AuthorizationFailure("Unknown SSH credential gate.") }
        return gate
    }
    func stop() { stopped = true; socket?.stop(); socket = nil; for gate in gates.values { gate.cancelAll() } }
    private func rebuildGates() {
        for gate in gates.values { gate.cancelAll() }; gates.removeAll()
        for credential in configuration.credentials {
            let gate = ToolApprovals(tool: .ssh, credentialKey: credential.secretName)
            gate.machineAuthentication = { [weak self] in
                guard let self else { throw AuthorizationFailure("SSH service stopped.") }
                try await self.authentication.authenticate()
            }
            gate.machineRevision = { [weak self] in self?.authentication.currentRevision ?? UUID() }
            gate.machineTouchID = { [weak self] in self?.authentication.requiresTouchID ?? true }
            gate.openDetails = { [weak self] in self?.openDetails() }
            gates[credential.gateID] = gate
        }
    }
    func change(_ data: Data) async throws {
        if let startupFailure { throw startupFailure }
        guard !stopped, !mutating, data.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("SSH settings are unavailable or busy.") }
        let edit = try JSONDecoder().decode(SSHAgentEdit.self, from: data)
        guard edit.generation == configuration.generation else { throw AuthorizationFailure("SSH settings changed. Review them again.") }
        mutating = true; defer { mutating = false }
        let authenticationRevision = authentication.currentRevision
        try await authentication.authenticate()
        try validateMutation(edit.generation, authenticationRevision)
        var next = configuration
        switch edit.action {
        case "enable": next.enabled = true
        case "disable": next.enabled = false
        case "rename":
            guard let index = next.credentials.firstIndex(where: { $0.id == edit.id }) else { throw AuthorizationFailure("SSH key no longer exists.") }
            next.credentials[index].name = edit.name
        case "remove":
            guard next.credentials.contains(where: { $0.id == edit.id }) else { throw AuthorizationFailure("SSH key no longer exists.") }
            next.credentials.removeAll { $0.id == edit.id }
        case "generate", "import":
            guard next.credentials.count < 32 else { throw AuthorizationFailure("SSH supports at most 32 keys.") }
            let value: String
            if edit.action == "generate" {
                let generated = try await SSHKeyTool.run("generate")
                guard let text = String(data: generated, encoding: .utf8) else { throw AuthorizationFailure("Invalid generated SSH key.") }
                value = text
            } else {
                guard let supplied = edit.credential, !supplied.isEmpty, supplied.utf8.count <= 1024 * 1024 else { throw AuthorizationFailure("Missing or oversized SSH key.") }
                value = supplied
            }
            let publicData = try await SSHKeyTool.run("public", credential: value)
            try validateMutation(edit.generation, authenticationRevision)
            guard let publicKey = String(data: publicData, encoding: .utf8) else { throw AuthorizationFailure("Invalid SSH public key.") }
            let credential = SSHAgentCredential(name: edit.name, publicKey: publicKey)
            next.credentials.append(credential)
            guard next.isValid else { throw AuthorizationFailure("Duplicate SSH key or invalid key name.") }
            // Publish metadata only after secret storage succeeds. A failed metadata
            // write may leave an unreachable private item, never an exposed key.
            try credentials.write(JSONEncoder().encode(CredentialValue(value: value)), account: credential.secretName)
        default: throw AuthorizationFailure("Unknown SSH action.")
        }
        guard next.isValid else { throw AuthorizationFailure("Invalid SSH key name or configuration.") }
        try validateMutation(edit.generation, authenticationRevision)
        next.generation = UUID()
        try store.write(JSONEncoder().encode(next), account: "configuration")
        let removed = configuration.credentials.filter { old in !next.credentials.contains { $0.id == old.id } }
        configuration = next; rebuildGates()
        socket?.stop(); socket = nil; failure = nil
        for credential in removed { try credentials.delete(credential.secretName) }
        if configuration.enabled {
            do { try start() } catch { failure = error.localizedDescription; throw error }
        }
    }
    private func validateMutation(_ generation: UUID, _ authenticationRevision: UUID) throws {
        guard !stopped, generation == configuration.generation, authenticationRevision == authentication.currentRevision else { throw AuthorizationFailure("SSH settings or authentication changed.") }
    }
    private func start() throws {
        let socket = SSHSocket(path: socketPath)
        try socket.start { [weak self] peer, packet, finish in
            Task { @MainActor in
                guard let self else { peer.stop(); finish(); return }
                await self.respond(peer: peer, packet: packet)
                finish()
            }
        }
        self.socket = socket
    }
    private func respond(peer: SSHSocketPeer, packet: Data) async {
        do {
            guard !stopped, configuration.enabled else { throw AuthorizationFailure("SSH agent is disabled.") }
            if packet == Data([11]) {
                var response = Data([12]); response.append(sshUInt(UInt32(configuration.credentials.count)))
                for credential in configuration.credentials {
                    guard let key = credential.publicKeyData else { throw AuthorizationFailure("Invalid SSH public key.") }
                    response.append(sshString(key)); response.append(sshString(Data(credential.name.utf8)))
                }
                _ = try peer.identity(); try peer.send(response); return
            }
            let execution = try peer.identity()
            let evidence = try ExecutionEvidence.capture(pid: execution.pid, requiredTarget: execution.path, kind: .sshClient)
            guard evidence.target == execution else { throw AuthorizationFailure("SSH client changed.") }
            let generation = configuration.generation, authenticationRevision = authentication.currentRevision
            let script = try BlessingService.shared.context(for: evidence)
            let inspection = try await SSHKeyTool.run("inspect", packet: packet)
            let arguments = try JSONDecoder().decode([String].self, from: inspection)
            guard arguments.count == 3, arguments[1].hasPrefix("public-key-sha256="),
                  let credential = configuration.credential(publicKeyDigest: String(arguments[1].dropFirst("public-key-sha256=".count))) else { throw AuthorizationFailure("Unknown SSH authentication key.") }
            let gate = try gate(credential.gateID)
            try validateRequest(peer, evidence, generation, authenticationRevision)
            let value: String = try await withCheckedThrowingContinuation { continuation in
                do {
                    try gate.submit(operation: .use, key: credential.secretName, evidence: evidence, proposed: nil, cancellation: peer.cancellation,
                        sshContext: "SSH key: \(credential.name) · \(credential.fingerprint)\n\(arguments.joined(separator: "\n"))\nShared or forwarded connections inherit the local client’s Launcher attribution.", validateContext: { [self] in try validateRequest(peer, evidence, generation, authenticationRevision) }, notify: {}, finish: { result, _ in
                            continuation.resume(with: result.flatMap { value in value.map(Result.success) ?? .failure(AuthorizationFailure("SSH credential disappeared.")) })
                        })
                } catch { continuation.resume(throwing: error) }
            }
            try validateRequest(peer, evidence, generation, authenticationRevision)
            let revision = gate.currentRevision, keyRevision = try gate.credentialRevision(credential.secretName)
            let signature = try await SSHKeyTool.run("sign", credential: value, packet: packet)
            try validateRequest(peer, evidence, generation, authenticationRevision)
            try script.validate()
            try gate.validateSSHRelease(evidence: evidence, revision: revision, credentialRevision: keyRevision)
            guard signature.first == 14 else { throw AuthorizationFailure("SSH signing failed.") }
            try peer.send(signature)
        } catch { try? peer.send(Data([5])) }
    }
    private func validateRequest(_ peer: SSHSocketPeer, _ evidence: ExecutionEvidence, _ generation: UUID, _ authenticationRevision: UUID) throws {
        guard !stopped, configuration.enabled, configuration.generation == generation,
              authentication.currentRevision == authenticationRevision, try peer.identity() == evidence.target else { throw AuthorizationFailure("SSH connection, settings or authority changed.") }
        try evidence.validate()
    }
}

private func sshUInt(_ value: UInt32) -> Data { var value = value.bigEndian; return withUnsafeBytes(of: &value) { Data($0) } }
private func sshString(_ value: Data) -> Data { var result = sshUInt(UInt32(value.count)); result.append(value); return result }
