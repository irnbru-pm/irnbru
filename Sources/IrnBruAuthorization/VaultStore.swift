import Foundation
import Security

// Only the menu helper receives this access-group entitlement. The app, installer,
// and gh have none; a service/account string by itself cannot access these items.
public struct VaultStore: Sendable {
    public enum CredentialService: String, CaseIterable, Sendable {
        case general = "dev.mxcl.irnbru.credentials"
        case awsLogin = "dev.mxcl.irnbru.aws-login"
        case awsSSO = "dev.mxcl.irnbru.aws-sso"
        case keyring = "dev.mxcl.irnbru.keyring"
        case az = "dev.mxcl.irnbru.azure-msal"
        case cf = "dev.mxcl.irnbru.cf-oauth"
        case doctl = "dev.mxcl.irnbru.doctl-sessions"
        case firebase = "dev.mxcl.irnbru.firebase-sessions"
        case fly = "dev.mxcl.irnbru.fly-tokens"
        case gcloud = "dev.mxcl.irnbru.gcloud-oauth"
        case railway = "dev.mxcl.irnbru.railway-sessions"
        case hog = "dev.mxcl.irnbru.hog-sessions"
        case supabase = "dev.mxcl.irnbru.supabase-sessions"
        case vercel = "dev.mxcl.irnbru.vercel-sessions"

        public var store: VaultStore { VaultStore(service: rawValue) }
    }
    public static let accessGroup = "ZU76A67LGU.dev.mxcl.irnbru.helper"
    private var isSecret: Bool { CredentialService(rawValue: service) != nil }
    private let service: String
    public init(service: String = CredentialService.general.rawValue) { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: Self.accessGroup,
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrSynchronizable as String: isSecret ? kSecAttrSynchronizableAny as Any : false]
    }
    public func read(_ account: String) throws -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let matches = result as? [[String: Any]], matches.count == 1, let result = matches[0][kSecValueData as String] as? Data else { throw AuthorizationFailure("Invalid Keychain result.") }
        return result
    }
    public func write(_ data: Data, account: String) throws {
        guard data.count <= 1024 * 1024 else { throw AuthorizationFailure("Keychain value exceeds the supported size.") }
        if let existing = try existingQuery(account) {
            try check(SecItemUpdate(existing as CFDictionary, Self.valueUpdate(data) as CFDictionary))
            return
        }
        var attributes = query(account)
        let defaults = isSecret ? try KeychainDefaults.load() : KeychainDefaults(syncEnabled: false)
        attributes.merge(defaults.creationAttributes) { _, new in new }
        attributes[kSecValueData as String] = data
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem, let existing = try existingQuery(account) {
            try check(SecItemUpdate(existing as CFDictionary, Self.valueUpdate(data) as CFDictionary))
        } else { try check(status) }
    }
    func insertCredential(_ value: String, account: String) throws {
        let encoded = try JSONEncoder().encode(CredentialValue(value: value))
        try insertIfAbsent(encoded, account: account)
        guard let data = try read(account),
              try JSONDecoder().decode(CredentialValue.self, from: data).value == value else {
            throw AuthorizationFailure("IrnBru already has different credentials for this account. The original was kept.")
        }
    }
    func insertGoogleCredential(_ data: Data, account: String) throws {
        try insertIfAbsent(data, account: account)
        guard let existing = try read(account),
              let stored = try JSONSerialization.jsonObject(with: existing) as? NSDictionary,
              let imported = try JSONSerialization.jsonObject(with: data) as? NSDictionary,
              stored == imported else {
            throw AuthorizationFailure("IrnBru already has a different Google credential for this account. The source record was kept.")
        }
    }
    private func insertIfAbsent(_ data: Data, account: String) throws {
        guard try existingQuery(account) == nil else { return }
        var attributes = query(account)
        attributes.merge(try KeychainDefaults.load().creationAttributes) { _, new in new }
        attributes[kSecValueData as String] = data
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecDuplicateItem { try check(status) }
    }
    // Updating a value must never change the item's original sync or lock policy.
    static func valueUpdate(_ data: Data) -> [String: Any] { [kSecValueData as String: data] }
    private func existingQuery(_ account: String) throws -> [String: Any]? {
        var lookup = query(account)
        lookup[kSecReturnAttributes as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let matches = result as? [[String: Any]], matches.count == 1 else {
            throw AuthorizationFailure("Ambiguous Keychain item; refusing to change it.")
        }
        var exact = query(account)
        exact[kSecAttrSynchronizable as String] = matches[0][kSecAttrSynchronizable as String] ?? false
        return exact
    }
    public func delete(_ account: String) throws {
        guard let exact = try existingQuery(account) else { return }
        let status = SecItemDelete(exact as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
    public func names() throws -> [String] {
        try itemAttributes().compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }
    public static func validSecretName(_ name: String) -> Bool {
        name.utf8.count <= 128 && name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
    }

    public func addSecret(_ name: String, value: String) throws {
        guard Self.validSecretName(name), !value.isEmpty, value.utf8.count <= 64 * 1024,
              !value.contains("\0") else { throw AuthorizationFailure("Enter a valid secret name and a value of up to 64 KiB.") }
        try insertCredential(value, account: "secret/" + name)
    }

    public func userSecret(_ name: String) throws -> String {
        guard Self.validSecretName(name), let data = try read("secret/" + name) else {
            throw AuthorizationFailure("Named secret unavailable.")
        }
        return try JSONDecoder().decode(CredentialValue.self, from: data).value
    }

    public func secretSummaries(accountPrefix: String? = nil) throws -> [SecretSummary] {
        try itemAttributes().filter { attributes in
            guard let accountPrefix else { return true }
            return (attributes[kSecAttrAccount as String] as? String)?.hasPrefix(accountPrefix) == true
        }.map { try SecretSummary(attributes: $0, namedSecrets: service == CredentialService.general.rawValue) }.sorted { $0.name < $1.name }
    }
    private func itemAttributes() throws -> [[String: Any]] {
        var query = query("")
        query.removeValue(forKey: kSecAttrAccount as String)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let attributes = result as? [[String: Any]] else { throw AuthorizationFailure("Invalid Keychain attributes.") }
        return attributes
    }
    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw AuthorizationFailure("Keychain operation failed (\(status)).") }
    }
}

public struct CredentialValue: Codable, Sendable {
    public let revision: UUID
    public let value: String
    public init(value: String) { revision = UUID(); self.value = value }
}
