import Foundation
import IrnBruAuthorization

@MainActor final class SSHService {
    private let store = VaultStore(service: sshAgentConfigurationService)
    private let credentials = VaultStore()
    private let authentication: ToolApprovals
    private var configuration = SSHAgentConfiguration()
    private(set) var gates: [String: ToolApprovals] = [:]
    var isRunning: Bool { socket != nil }
    private var socket: SSHSocket?
    private var failure: String?
    private var startupFailure: Error?
    private var mutating = false
    private var stopped = false
    var gateCreated: (ToolApprovals) -> Void = { _ in }
    let socketPath = NSHomeDirectory() + "/.local/share/irnbru/ssh-agent.sock"

    init(authentication: ToolApprovals) {
        self.authentication = authentication
        do {
            if let data = try store.read("configuration") { configuration = try JSONDecoder().decode(SSHAgentConfiguration.self, from: data) }
            rebuildGates()
            if configuration.enabled {
                try Self.updateRouting(enabled: true) { try start() }
            }
        } catch { startupFailure = error; failure = error.localizedDescription }
    }

    func snapshot() async throws -> Data {
        let current = configuration
        let entries = try credentials.secretSummaries(accountPrefix: sshCredentialSecretName)
        let saved = Dictionary(entries.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = await Task.detached {
            let directory = NSHomeDirectory() + "/.ssh"
            let files = (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? []
            let paths = Set(files.filter { !$0.hasPrefix(".") && !$0.hasSuffix(".pub") }.sorted().prefix(128).map { directory + "/" + $0 })
                .union(current.credentials.compactMap(\.path))
            var rows: [SSHKeyRow] = paths.sorted().compactMap { path in
                let enrolled = current.credentials.first { $0.path == path }
                do {
                    let file = try SSHKeyFile.read(path)
                    return SSHKeyRow(path: path, publicKey: file.publicKey, status: file.status, supported: file.supported,
                        credentialID: enrolled?.id, passphraseStatus: enrolled.map {
                            file.matches($0) ? (saved[$0.secretName] != nil ? "Saved" : "Not saved") : "File changed — import again"
                        } ?? "Not saved")
                } catch {
                    guard enrolled != nil || files.contains(URL(fileURLWithPath: path).lastPathComponent + ".pub") || URL(fileURLWithPath: path).lastPathComponent.hasPrefix("id_") else { return nil }
                    return SSHKeyRow(path: path, status: error.localizedDescription, credentialID: enrolled?.id, passphraseStatus: enrolled == nil ? "Not saved" : "Unavailable")
                }
            }
            rows += current.credentials.filter { $0.path == nil }.map {
                SSHKeyRow(path: $0.name, publicKey: $0.publicKey, status: "Legacy key in Keychain", credentialID: $0.id, passphraseStatus: "Private key stored")
            }
            return rows.map { row in
                var row = row
                if let key = current.credentials.first(where: { $0.id == row.credentialID }) {
                    row.storage = saved[key.secretName]
                }
                return row
            }
        }.value
        guard current.generation == configuration.generation else { throw AuthorizationFailure("SSH settings changed; refreshing.") }
        return try JSONEncoder().encode(SSHAgentSnapshot(configuration: current, socketPath: socketPath, error: failure, keys: keys))
    }
    func gateName(for gate: ToolApprovals) -> String? {
        guard gate.tool == .ssh,
              let credential = configuration.credentials.first(where: { gates[$0.gateID] === gate }) else { return nil }
        return "SSH Agent (\(credential.name))"
    }

    func gate(_ id: String) throws -> ToolApprovals {
        guard let gate = gates[id], !stopped else { throw AuthorizationFailure("Unknown SSH credential gate.") }
        return gate
    }
    func stop() { stopped = true; socket?.stop(); socket = nil; for gate in gates.values { gate.cancelAll() } }
    private func rebuildGates() {
        for gate in gates.values { gate.cancelAll() }; gates.removeAll()
        for credential in configuration.credentials {
            let gate = ToolApprovals(tool: .ssh, sshCredential: credential)
            gate.machineAuthentication = { [weak self] prompt, action in
                guard let self else { throw AuthorizationFailure("SSH service stopped.") }
                try await self.authentication.authenticate(in: prompt, action: action)
            }
            gate.machineRevision = { [weak self] in self?.authentication.currentRevision ?? UUID() }
            gate.machineTouchID = { [weak self] in self?.authentication.requiresTouchID ?? true }
            gates[credential.gateID] = gate
            gateCreated(gate)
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
        case "passphrase":
            guard let path = edit.path, let passphrase = edit.credential, let expectedPublic = edit.publicKey else {
                throw AuthorizationFailure("Choose a key and enter its passphrase.")
            }
            let file = try await Task.detached { try SSHKeyFile.read(path) }.value
            guard file.publicKey == expectedPublic else { throw AuthorizationFailure("SSH key changed. Review it again.") }
            let publicData = try await SSHKeyTool.run("public", credential: file.credential(passphrase: passphrase))
            try validateMutation(edit.generation, authenticationRevision)
            guard let publicKey = String(data: publicData, encoding: .utf8),
                  SSHAgentCredential(name: "verified", publicKey: publicKey).publicKeyData == SSHAgentCredential(name: "reviewed", publicKey: expectedPublic).publicKeyData,
                  try SSHKeyFile.read(path).digest == file.digest else { throw AuthorizationFailure("SSH key changed during enrollment.") }
            // Re-enrolling the same file/key preserves its policy; a different key
            // or legacy custody migration gets fresh authority and a new secret item.
            let existing = next.credentials.first { $0.path == path && $0.publicKeyData == SSHAgentCredential(name: "key", publicKey: publicKey).publicKeyData }
            let credential = SSHAgentCredential(id: existing?.id ?? UUID().uuidString,
                name: existing?.name ?? URL(fileURLWithPath: path).lastPathComponent, publicKey: publicKey, path: path, fileDigest: file.digest)
            next.credentials.removeAll { $0.path == path || $0.publicKeyData == credential.publicKeyData }
            next.credentials.append(credential)
            guard next.isValid else { throw AuthorizationFailure("Invalid SSH key or too many keys (maximum 32).") }
            try credentials.write(JSONEncoder().encode(CredentialValue(value: passphrase)), account: credential.secretName)
        default: throw AuthorizationFailure("Unknown SSH action.")
        }
        guard next.isValid else { throw AuthorizationFailure("Invalid SSH key name or configuration.") }
        try validateMutation(edit.generation, authenticationRevision)
        next.generation = UUID()
        let encoded = try JSONEncoder().encode(next)
        if edit.action == "enable" || edit.action == "disable" {
            try Self.updateRouting(enabled: next.enabled) {
                try store.write(encoded, account: "configuration")
            }
        } else { try store.write(encoded, account: "configuration") }
        let removed = configuration.credentials.filter { old in !next.credentials.contains { $0.id == old.id } }
        configuration = next; rebuildGates()
        socket?.stop(); socket = nil; failure = nil
        for credential in removed where credential.path != nil || edit.action == "remove" {
            try credentials.delete(credential.secretName)
        } // Legacy private-key items are retained as recovery copies when migrating.
        if configuration.enabled {
            do { try start() } catch { failure = error.localizedDescription; throw error }
        }
    }
    nonisolated static func updateRouting(enabled: Bool, home: String = NSHomeDirectory(), commit: () throws -> Void) throws {
        try GitSSHConfiguration.update(enabled: enabled, home: home) {
            try SSHClientConfiguration.update(enabled: enabled, directory: home + "/.ssh", commit: commit)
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
    // Display context only. Authorization uses the live signatures and transport checks.
    static func ordinaryGitNotice(ancestorPaths: [String]) -> String? {
        guard let parent = ancestorPaths.first else { return nil }
        let git = URL(fileURLWithPath: parent)
        guard git.lastPathComponent == "git" else { return nil }
        var explanation = "Git requested ordinary SSH authentication. The SSH key’s policy applies. Git + SSH permissions require Apple or IrnBru Git with the IrnBru transport."
        if let bundle = git.pathComponents.lastIndex(where: { $0.hasSuffix(".app") }) {
            let appPath = NSString.path(withComponents: Array(git.pathComponents[...bundle]))
            if ancestorPaths.dropFirst().contains(where: { $0.hasPrefix(appPath + "/") }) {
                let app = URL(fileURLWithPath: appPath).deletingPathExtension().lastPathComponent
                explanation = "\(app) is using its bundled Git. The SSH key’s policy applies. Select Apple Git (/usr/bin/git) or IrnBru Git in \(app)’s Git settings to use its git + ssh permissions."
            }
        }
        return explanation
    }

    private func respond(peer: SSHSocketPeer, packet: Data) async {
        do {
            guard !stopped, configuration.enabled else { throw AuthorizationFailure("SSH agent is disabled.") }
            if packet == Data([11]) {
                let available = configuration.credentials.filter { key in
                    guard let path = key.path else { return true }
                    return (try? SSHKeyFile.read(path).matches(key)) == true
                }
                var response = Data([12]); response.append(sshUInt(UInt32(available.count)))
                for credential in available {
                    guard let key = credential.publicKeyData else { throw AuthorizationFailure("Invalid SSH public key.") }
                    response.append(sshString(key)); response.append(sshString(Data(credential.name.utf8)))
                }
                _ = try peer.identity(); try peer.send(response); return
            }
            let execution = try peer.identity()
            let generation = configuration.generation, authenticationRevision = authentication.currentRevision
            let initial = try await ExecutionEvidence.inspect(execution, requiredTarget: execution.path, kind: .sshClient)
            let evidence = initial.evidence
            let (git, gitReviewReason) = await Task.detached { () -> (GitSSHOperation?, String?) in
                do {
                    return (try GitSSHOperation.capture(evidence), nil)
                } catch is GitSSHOperation.TransportMismatch {
                    return (nil, """
                        Git started SSH without IrnBru’s configured options, so IrnBru can’t auto-approve this Git operation. “Allow Once” lets this connection authenticate with your SSH key.

                        If your app overrides Git’s SSH command, ask its developers to honor core.sshCommand.
                        """)
                } catch {
                    return (nil, "IrnBru could not verify the Git operation. Approving once permits SSH authentication with this key.")
                }
            }.value
            let gitNotice = git == nil && gitReviewReason == nil ? Self.ordinaryGitNotice(ancestorPaths: evidence.ancestors.map(\.path)) : nil
            let inspection = try await SSHKeyTool.run("inspect", packet: packet)
            let arguments = try JSONDecoder().decode([String].self, from: inspection)
            guard arguments.count == 3, arguments[1].hasPrefix("public-key-sha256="),
                  let credential = configuration.credential(publicKeyDigest: String(arguments[1].dropFirst("public-key-sha256=".count))) else { throw AuthorizationFailure("Unknown SSH authentication key.") }
            let file: SSHKeyFile?
            if let path = credential.path {
                let current = try await Task.detached { try SSHKeyFile.read(path) }.value
                guard current.matches(credential) else { throw AuthorizationFailure("SSH key changed; import its passphrase again.") }
                file = current
            } else { file = nil }
            let validation = try await evidence.verify(seals: initial.seals)
            let gate = try gate(credential.gateID)
            let prepared = try await gate.prepareRequest(validation, gitSSH: git)
            let script = prepared.script
            try validatePeer(peer, evidence, generation, authenticationRevision)
            let enrollment = ToolApprovals.IntermediaryEnrollment()
            let (value, revision, keyRevision): (String, UUID, UUID?) = try await withCheckedThrowingContinuation { continuation in
                do {
                    try gate.submit(operation: .use, key: credential.secretName, prepared: prepared, proposed: nil, cancellation: peer.cancellation, enrollment: enrollment,
                        gitSSH: git, gitSSHNotice: gitNotice, gitReviewReason: gitReviewReason, sshContext: "SSH key: \(credential.name) · \(credential.fingerprint)\n\(arguments.joined(separator: "\n"))\nShared or forwarded connections inherit the local client’s Launcher attribution.", validateContext: { [self] in try validatePeer(peer, evidence, generation, authenticationRevision) }, notify: {}, finish: { result, _ in
                            continuation.resume(with: Result {
                                guard let value = try result.get() else { throw AuthorizationFailure("SSH credential disappeared.") }
                                return (value, gate.currentRevision, try gate.credentialRevision(credential.secretName))
                            })
                        })
                } catch { continuation.resume(throwing: error) }
            }
            try validatePeer(peer, evidence, generation, authenticationRevision)
            let signingValue = try file.map { try $0.credential(passphrase: value) } ?? value
            let signingValidation = try await evidence.verify(seals: initial.seals)
            try validatePeer(peer, evidence, generation, authenticationRevision)
            try gate.validateSSHRelease(evidence: evidence, validation: signingValidation, revision: revision, credentialRevision: keyRevision)
            let signature = try await SSHKeyTool.run("sign", credential: signingValue, packet: packet)
            let releaseValidation = try await evidence.verify(seals: initial.seals)
            let controllers = try await script.verifyControllers()
            if let file {
                guard try SSHKeyFile.read(file.path).matches(credential) else { throw AuthorizationFailure("SSH key changed during signing.") }
            }
            try validatePeer(peer, evidence, generation, authenticationRevision)
            try script.validate(using: controllers)
            try gate.validateSSHRelease(evidence: evidence, validation: releaseValidation, revision: revision, credentialRevision: keyRevision)
            guard signature.first == 14 else { throw AuthorizationFailure("SSH signing failed.") }
            try enrollment.save?()
            try peer.send(signature)
        } catch { try? peer.send(Data([5])) }
    }
    private func validatePeer(_ peer: SSHSocketPeer, _ evidence: ExecutionEvidence, _ generation: UUID, _ authenticationRevision: UUID) throws {
        guard !stopped, configuration.enabled, configuration.generation == generation,
              authentication.currentRevision == authenticationRevision, try peer.identity() == evidence.target else { throw AuthorizationFailure("SSH connection, settings or authority changed.") }
    }
}

private func sshUInt(_ value: UInt32) -> Data { var value = value.bigEndian; return withUnsafeBytes(of: &value) { Data($0) } }
private func sshString(_ value: Data) -> Data { var result = sshUInt(UInt32(value.count)); result.append(value); return result }
