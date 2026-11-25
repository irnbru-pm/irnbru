import Foundation
import Darwin
import Security
import CryptoKit

public let sshCredentialSecretName = "BRU_SSH_CREDENTIAL"
public let sshAgentConfigurationService = "dev.mxcl.irnbru.ssh-agent"

/// The legacy identity is reserved for the original credential and its policy.
public struct SSHAgentCredential: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public var name: String
    public let publicKey: String
    public let path: String?
    public let fileDigest: String?
    public var secretName: String { id == "legacy" ? sshCredentialSecretName : sshCredentialSecretName + "_" + id }
    public var gateID: String { id == "legacy" ? "ssh-agent" : "ssh-agent/" + id }
    public var publicKeyData: Data? {
        let fields = publicKey.split(separator: " ")
        guard fields.count >= 2 else { return nil }
        return Data(base64Encoded: String(fields[1]))
    }
    public var publicKeyDigest: String? {
        publicKeyData.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
    public var fingerprint: String {
        publicKeyData.map { "SHA256:" + Data(SHA256.hash(data: $0)).base64EncodedString()
            .replacingOccurrences(of: "=", with: "") } ?? "Invalid public key"
    }
    public init(id: String = UUID().uuidString, name: String, publicKey: String, path: String? = nil, fileDigest: String? = nil) {
        self.id = id
        self.name = name
        self.path = path; self.fileDigest = fileDigest
        self.publicKey = publicKey
    }
}

public func isSSHAgentGateID(_ id: String) -> Bool {
    id == "ssh-agent" || id.hasPrefix("ssh-agent/")
}

public struct SSHAgentConfiguration: Codable, Equatable, Sendable {
    public var generation: UUID = UUID()
    public var enabled: Bool
    public var gitSSHEnabled = false
    public var credentials: [SSHAgentCredential]
    public init(enabled: Bool = false, publicKey: String = "") {
        self.enabled = enabled
        credentials = publicKey.isEmpty ? [] : [SSHAgentCredential(id: "legacy", name: "Original Key", publicKey: publicKey)]
    }
    public init(enabled: Bool, credentials: [SSHAgentCredential]) {
        self.enabled = enabled
        self.credentials = credentials
    }
    private enum CodingKeys: String, CodingKey { case generation, enabled, gitSSHEnabled, credentials, publicKey, version }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        generation = try values.decode(UUID.self, forKey: .generation)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        gitSSHEnabled = try values.decodeIfPresent(Bool.self, forKey: .gitSSHEnabled) ?? false
        if values.contains(.version) {
            guard [2, 3].contains(try values.decode(Int.self, forKey: .version)) else { throw SSHAgentError.invalidConfiguration }
            credentials = try values.decode([SSHAgentCredential].self, forKey: .credentials)
        } else {
            // Never interpret a damaged new catalog as legacy, losing denial or key identity.
            guard !values.contains(.credentials) else { throw SSHAgentError.invalidConfiguration }
            let publicKey = try values.decode(String.self, forKey: .publicKey)
            credentials = publicKey.isEmpty ? [] : [SSHAgentCredential(id: "legacy", name: "Original Key", publicKey: publicKey)]
        }
        guard isValid else { throw SSHAgentError.invalidConfiguration }
    }
    public func encode(to encoder: Encoder) throws {
        guard isValid else { throw SSHAgentError.invalidConfiguration }
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(3, forKey: .version)
        try values.encode(generation, forKey: .generation)
        try values.encode(enabled, forKey: .enabled)
        try values.encode(gitSSHEnabled, forKey: .gitSSHEnabled)
        try values.encode(credentials, forKey: .credentials)
    }
    public var isValid: Bool {
        credentials.count <= 32
            && Set(credentials.map(\.id)).count == credentials.count
            && Set(credentials.compactMap(\.publicKeyDigest)).count == credentials.count
            && credentials.allSatisfy {
                ($0.id == "legacy" || UUID(uuidString: $0.id)?.uuidString == $0.id)
                    && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && $0.name.utf8.count <= 128 && !$0.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
                    && (($0.path == nil && $0.fileDigest == nil) || ($0.path?.hasPrefix("/") == true && $0.path!.utf8.count <= 4096 && $0.fileDigest?.count == 64 && $0.fileDigest!.allSatisfy { $0.isHexDigit }))
                    && $0.publicKey.utf8.count <= 4096 && $0.publicKeyData?.isEmpty == false
            }
    }
    public func credential(publicKeyDigest: String) -> SSHAgentCredential? {
        guard enabled, isValid else { return nil }
        return credentials.first { $0.publicKeyDigest == publicKeyDigest }
    }
}


public enum SSHAgentError: Error { case invalidConfiguration }
public struct SSHKeyRow: Codable, Equatable, Sendable {
    public let path: String
    public let publicKey: String
    public let status: String
    public let supported: Bool
    public let credentialID: String?
    public let passphraseStatus: String
    public init(path: String, publicKey: String = "", status: String, supported: Bool = false, credentialID: String? = nil, passphraseStatus: String = "Not saved") {
        self.path = path; self.publicKey = publicKey; self.status = status; self.supported = supported
        self.credentialID = credentialID; self.passphraseStatus = passphraseStatus
    }
}

public struct SSHAgentSnapshot: Codable, Sendable {
    public let configuration: SSHAgentConfiguration
    public let keys: [SSHKeyRow]
    public let socketPath: String
    public let error: String?
    public init(configuration: SSHAgentConfiguration, socketPath: String, error: String?, keys: [SSHKeyRow] = []) {
        self.keys = keys
        self.configuration = configuration; self.socketPath = socketPath; self.error = error
    }
}

public struct SSHAgentEdit: Codable, Sendable {
    public let generation: UUID
    public let action: String
    public let id: String?
    public let name: String
    public let credential: String?
    public let path: String?
    public let publicKey: String?
    public init(generation: UUID, action: String, id: String? = nil, name: String = "", credential: String? = nil, path: String? = nil, publicKey: String? = nil) {
        self.path = path; self.publicKey = publicKey
        self.generation = generation; self.action = action; self.id = id; self.name = name; self.credential = credential
    }
}
