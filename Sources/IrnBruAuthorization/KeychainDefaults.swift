import Foundation
import Security

public struct KeychainDefaults: Codable, Equatable, Sendable {
    public var syncEnabled: Bool
    public var accessibleAfterFirstUnlock: Bool
    public var rememberApprovals: Bool
    public var revision: UUID
    public init(syncEnabled: Bool = true, accessibleAfterFirstUnlock: Bool = true, rememberApprovals: Bool = true, revision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) {
        self.rememberApprovals = rememberApprovals
        self.syncEnabled = syncEnabled; self.accessibleAfterFirstUnlock = accessibleAfterFirstUnlock; self.revision = revision
    }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        syncEnabled = try fields.decode(Bool.self, forKey: .syncEnabled)
        accessibleAfterFirstUnlock = try fields.decode(Bool.self, forKey: .accessibleAfterFirstUnlock)
        rememberApprovals = try fields.decodeIfPresent(Bool.self, forKey: .rememberApprovals) ?? true
        revision = try fields.decode(UUID.self, forKey: .revision)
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
