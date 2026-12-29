import Foundation
import CryptoKit
import Darwin

public struct AWSProfileRow: Codable, Sendable {
    public let name: String
    public let kind: String
    public let status: String
    public var credentialDetails: String? = nil
    public let importDigest: String?
    public let hasStoredCredentials: Bool?
    public var storage: SecretSummary? = nil
    public let canStore: Bool
}

public struct AWSProfiles: Sendable {
    public static let prefix = "AWS_PROFILE_"
    let config: String
    let values: [String: [String: String]]

    public init(config: String, credentials: String) throws {
        self.config = config
        var merged = try AWSProfileChain.sections(config)
        for (name, fields) in try AWSProfileChain.sections(credentials, credentialsFile: true) {
            // Shared credentials override only credential fields, not role/provider configuration.
            let credentialFields = ["aws_access_key_id", "aws_secret_access_key", "aws_session_token", "aws_security_token"]
            if credentialFields.contains(where: { fields[$0] != nil }) {
                for key in credentialFields { merged[name]?[key] = nil }
            }
            for key in credentialFields {
                if let value = fields[key] { merged[name, default: [:]][key] = value }
            }
            if merged[name] == nil { merged[name] = [:] }
        }
        guard merged.count <= 256 else { throw AWSCredentialError.invalidConfig("too many profiles") }
        values = merged
    }
    package struct SignIn: Equatable, Sendable {
        package let session: String
        package let profile: String
        package var sharedProfiles: [String] = []
    }

    package var ssoSignIns: [SignIn] {
        var sessions: [String: SignIn] = [:]
        for name in values.keys.sorted() where values[name]?["sso_session"] != nil {
            guard let chain = try? AWSProfileChain.parse(config, selectedProfile: name),
                  let sso = chain.sso else { continue }
            let key = sso.sessionKey
            if sessions[key] == nil {
                sessions[key] = SignIn(session: sso.sessionName, profile: name)
            } else {
                sessions[key]?.sharedProfiles.append(name)
            }
        }
        return sessions.values.sorted { $0.session < $1.session }
    }

    public static func key(_ name: String) throws -> String {
        guard !name.isEmpty, name.utf8.count <= 128,
              name.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45,46,95,64,43].contains($0) }) else {
            throw AWSCredentialError.invalidConfig("invalid profile name")
        }
        return prefix + name.utf8.map { String(format: "%02X", $0) }.joined()
    }
    public static func name(forKey key: String) -> String? {
        guard key.hasPrefix(prefix) else { return nil }
        let hex = Array(key.dropFirst(prefix.count))
        guard hex.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        for index in stride(from: 0, to: hex.count, by: 2) {
            guard let byte = UInt8(String(hex[index...index+1]), radix: 16) else { return nil }
            bytes.append(byte)
        }
        guard let name = String(bytes: bytes, encoding: .utf8), (try? Self.key(name)) == key else { return nil }
        return name
    }
    public func credential(_ name: String) throws -> AWSCredentials {
        _ = try Self.key(name)
        let chain = try AWSProfileChain.parse(config, selectedProfile: name, storedProfiles: Set(values.keys))
        guard chain.profiles.count == 1, chain.sso == nil else { throw AWSCredentialError.unsupportedProfile("import the role’s source profile instead") }
        return try AWSProfileChain.importCredentials(values[name] ?? [:])
    }
    public func digest(_ name: String) throws -> String {
        let credential = try credential(name)
        return SHA256.hash(data: Data((name + "\0" + credential.accessKeyID + "\0" + credential.secretAccessKey).utf8)).map { String(format: "%02x", $0) }.joined()
    }
    public func rows(stored: Set<String>, consoleProfiles: Set<String> = [],
                     accessKeys: [String: SecretSummary] = [:], consoleSessions: [String: SecretSummary] = [:],
                     ssoSessions: [String: SecretSummary] = [:]) -> [AWSProfileRow] {
        Set(values.keys).union(stored).union(consoleProfiles).sorted().map { name in
            do {
                let chain = try AWSProfileChain.parse(config, selectedProfile: name, storedProfiles: stored.union(Set(values.keys).subtracting(consoleProfiles)), consoleProfiles: consoleProfiles)
                let base = chain.profiles[0].name
                let storage: SecretSummary?
                if let sso = chain.sso { storage = ssoSessions[sso.sessionKey] }
                else if chain.profiles[0].consoleLogin { storage = consoleSessions[base] }
                else { storage = accessKeys[base] }
                if chain.selected.consoleLogin {
                    return AWSProfileRow(name: name, kind: "Console login", status: "Signed in with IrnBru", importDigest: nil, hasStoredCredentials: true, storage: storage, canStore: false)
                }
                if let sso = chain.sso {
                    return AWSProfileRow(name: name, kind: "IAM Identity Center", status: storage == nil ? "No saved session" : "Protected", credentialDetails: "\(sso.accountID) / \(sso.roleName)", importDigest: nil, hasStoredCredentials: stored.contains(name) || consoleProfiles.contains(name), storage: storage, canStore: false)
                }
                if chain.profiles.count > 1 {
                    return AWSProfileRow(name: name, kind: "Role → \(chain.profiles[chain.profiles.count - 2].name)", status: stored.union(consoleProfiles).contains(base) ? "Uses protected \(base)" : "Import source: \(base)", importDigest: nil, hasStoredCredentials: stored.contains(name) || consoleProfiles.contains(name), storage: storage, canStore: false)
                }
                let digest = try? digest(name)
                return AWSProfileRow(name: name, kind: "Access keys", status: stored.contains(name) ? "Protected" : digest != nil ? "Available to import" : "No supported access keys", importDigest: digest, hasStoredCredentials: stored.contains(name) || consoleProfiles.contains(name), storage: storage, canStore: true)
            } catch {
                return AWSProfileRow(name: name, kind: "Unsupported", status: error.localizedDescription, importDigest: nil, hasStoredCredentials: stored.contains(name) || consoleProfiles.contains(name), storage: consoleSessions[name] ?? accessKeys[name], canStore: false)
            }
        }
    }
    public static func load(directory: String = NSHomeDirectory() + "/.aws") throws -> Self {
        try Self(config: read(directory + "/config"), credentials: read(directory + "/credentials"))
    }
    package static func read(_ path: String) throws -> String {
        try read(path, strictCacheFile: false)
    }

    static func read(_ path: String, strictCacheFile: Bool) throws -> String {
        let fd = open(path, O_RDONLY | O_CLOEXEC | (strictCacheFile ? O_NOFOLLOW_ANY : O_NOFOLLOW) | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return "" }
            throw AWSCredentialError.invalidConfig("cannot open AWS profile file")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), !strictCacheFile || info.st_nlink == 1, info.st_mode & 0o022 == 0, info.st_size <= 256 * 1024 else {
            throw AWSCredentialError.invalidConfig("AWS profile files must be user-owned regular files of at most 256 KiB, without group/other write access")
        }
        let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 256 * 1024 + 1) ?? Data()
        guard data.count <= 256 * 1024, let text = String(data: data, encoding: .utf8) else { throw AWSCredentialError.invalidConfig("invalid AWS profile file") }
        return text
    }
}
