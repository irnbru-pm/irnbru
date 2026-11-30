import Foundation
import Security

public struct SecretSummary: Codable, Sendable {
    public let name: String
    public internal(set) var owner: String?
    public internal(set) var displayName: String?
    public let syncEnabled: Bool?
    public let accessibility: String?
    public let created: Date?
    public let modified: Date?

    init(attributes: [String: Any]) throws {
        guard let name = attributes[kSecAttrAccount as String] as? String else {
            throw AuthorizationFailure("Invalid Keychain account attributes.")
        }
        self.name = name.hasPrefix("secret/") ? String(name.dropFirst("secret/".count)) : name
        syncEnabled = attributes[kSecAttrSynchronizable as String] as? Bool
        accessibility = attributes[kSecAttrAccessible as String] as? String
        created = attributes[kSecAttrCreationDate as String] as? Date
        modified = attributes[kSecAttrModificationDate as String] as? Date
    }

    public var availableWhenLocked: String {
        guard let accessibility else { return "Unknown" }
        if [kSecAttrAccessibleAfterFirstUnlock, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
            .contains(where: { $0 as String == accessibility }) { return "After first unlock" }
        if [kSecAttrAccessibleWhenUnlocked, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly]
            .contains(where: { $0 as String == accessibility }) { return "No" }
        return "Unknown"
    }
}
