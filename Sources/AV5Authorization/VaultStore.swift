import Foundation
import Security

// Only the menu helper receives this access-group entitlement. The app, installer,
// and gh have none; a service/account string by itself cannot access these items.
public struct VaultStore: Sendable {
    public static let accessGroup = "ZU76A67LGU.com.automicvault.av5.helper"
    private let service: String
    public init(service: String = "com.automicvault.av5.credentials") { self.service = service }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service, kSecAttrAccount as String: account,
         kSecAttrAccessGroup as String: Self.accessGroup,
         kSecUseDataProtectionKeychain as String: true,
         kSecAttrSynchronizable as String: false]
    }
    public func read(_ account: String) throws -> Data? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let result = result as? Data else { throw AuthorizationFailure("Invalid Keychain result.") }
        return result
    }
    public func write(_ data: Data, account: String) throws {
        guard data.count <= 1024 * 1024 else { throw AuthorizationFailure("Keychain value exceeds the supported size.") }
        var attributes = query(account)
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status == errSecDuplicateItem {
            try check(SecItemUpdate(query(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary))
        } else { try check(status) }
    }
    public func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }
    public func names() throws -> [String] {
        var query = query("")
        query.removeValue(forKey: kSecAttrAccount as String)
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let attributes = result as? [[String: Any]] else { throw AuthorizationFailure("Invalid Keychain attributes.") }
        return attributes.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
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
