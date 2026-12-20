import Foundation
import Security

public enum ApprovalDuration: Int, CaseIterable, Codable, Sendable {
    case one = 1, two = 2, five = 5, ten = 10

    public static let standard = Self.five
    public var label: String { self == .one ? "1 minute" : "\(rawValue) minutes" }
    public var allowTitle: String { "Allow for " + label.capitalized }
    public var touchIDTitle: String { "Allow matching requests for " + label }
    var interval: Duration { .seconds(rawValue * 60) }
}

public struct KeychainDefaults: Codable, Equatable, Sendable {
    public var syncEnabled: Bool
    public var accessibleAfterFirstUnlock: Bool
    public var rememberApprovals: Bool
    public var approvalDuration: ApprovalDuration
    public var revision: UUID
    public init(syncEnabled: Bool = true, accessibleAfterFirstUnlock: Bool = true, rememberApprovals: Bool = true, approvalDuration: ApprovalDuration = .standard, revision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) {
        self.approvalDuration = approvalDuration
        self.rememberApprovals = rememberApprovals
        self.syncEnabled = syncEnabled; self.accessibleAfterFirstUnlock = accessibleAfterFirstUnlock; self.revision = revision
    }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        syncEnabled = try fields.decode(Bool.self, forKey: .syncEnabled)
        accessibleAfterFirstUnlock = try fields.decode(Bool.self, forKey: .accessibleAfterFirstUnlock)
        rememberApprovals = try fields.decodeIfPresent(Bool.self, forKey: .rememberApprovals) ?? true
        approvalDuration = try fields.decodeIfPresent(ApprovalDuration.self, forKey: .approvalDuration) ?? .standard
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
