import Foundation
import Security

public struct KeychainDefaults: Codable, Equatable, Sendable {
    public var syncEnabled: Bool
    public var accessibleAfterFirstUnlock: Bool
    public var revision: UUID
    public init(syncEnabled: Bool = true, accessibleAfterFirstUnlock: Bool = true, revision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) {
        self.syncEnabled = syncEnabled; self.accessibleAfterFirstUnlock = accessibleAfterFirstUnlock; self.revision = revision
    }
    public static let store = VaultStore(service: "dev.mxcl.irnbru.keychain-defaults")
    public static func load() throws -> Self {
        guard let data = try store.read("defaults") else { return Self() }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    var creationAttributes: [String: Any] {
        let accessibility: CFString
        switch (syncEnabled, accessibleAfterFirstUnlock) {
        case (true, true): accessibility = kSecAttrAccessibleAfterFirstUnlock
        case (true, false): accessibility = kSecAttrAccessibleWhenUnlocked
        case (false, true): accessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        case (false, false): accessibility = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        return [kSecAttrSynchronizable as String: syncEnabled, kSecAttrAccessible as String: accessibility]
    }
}
