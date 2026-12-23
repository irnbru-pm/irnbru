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

public enum Paranoia: String, CaseIterable, Codable, Sendable {
    case paranoid = "Paranoid", sensible = "Sensible", yolo = "YOLO"

    package func allowsPackageChange(from evidence: ExecutionEvidence) -> Bool {
        guard self == .yolo, evidence.kind == .managementApp || evidence.kind == .scriptRunner,
              let launcher = evidence.launchers.first else { return false }
        return evidence.admitsLauncher(launcher)
    }

    public func defaultAccess(for tool: CredentialTool) -> SecretGateProtection {
        switch tool {
        case .ssh, .gpg, .keyring: return .noAccess
        default: break
        }
        switch self {
        case .paranoid: return .noAccess
        case .sensible: return .readOnly
        case .yolo: return .fullExceptSecretDumps
        }
    }
}

public struct KeychainDefaults: Codable, Equatable, Sendable {
    public var gatePreset: Paranoia
    public var syncEnabled: Bool
    public var accessibleAfterFirstUnlock: Bool
    public var rememberApprovals: Bool
    public var approvalDuration: ApprovalDuration
    public var revision: UUID
    public init(syncEnabled: Bool = true, accessibleAfterFirstUnlock: Bool = true, rememberApprovals: Bool = true, approvalDuration: ApprovalDuration = .standard, gatePreset: Paranoia = .sensible, revision: UUID = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!) {
        self.gatePreset = gatePreset
        self.approvalDuration = approvalDuration
        self.rememberApprovals = rememberApprovals
        self.syncEnabled = syncEnabled; self.accessibleAfterFirstUnlock = accessibleAfterFirstUnlock; self.revision = revision
    }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        gatePreset = try fields.decodeIfPresent(Paranoia.self, forKey: .gatePreset) ?? .sensible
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
