import Foundation

public enum GatePolicyTool: String, Sendable {
    case keyring, gh, aws, az, doctl, fly, cf, gcloud, ssh, vercel, firebase, hog, supabase, railway
    public var title: String { CredentialTool(rawValue: rawValue)!.title }
}

/// The policy boundary needed by the pending operation, independent of launcher admission.
public enum GatePolicyHint: Codable, Equatable, Sendable {
    case allowThrough(SecretGateProtection)
    case unknown
    case credentialChange

    package init(tool: GatePolicyTool, operation: CredentialOperation,
                 classification: SecretGateRequestClassification, gitPush: Bool?) {
        guard operation == .use else { self = .credentialChange; return }
        if tool == .ssh {
            self = .allowThrough(gitPush.map { $0 ? .fullExceptSecretDumps : .readOnly } ?? .fullIncludingSecretDumps)
        } else if let level = GatePolicyRegions.levels(for: tool).first(where: { $0.allows(classification) }) {
            self = .allowThrough(level)
        } else {
            self = .unknown
        }
    }
}

extension CredentialRequest {
    package var gatePolicyHint: GatePolicyHint? {
        guard let tool = GatePolicyTool(rawValue: tool.rawValue) else { return nil }
        return GatePolicyHint(tool: tool, operation: operation, classification: classification, gitPush: gitSSH?.isPush)
    }
}

/// Port of AV4's track coordinates. Presentation only; the helper still validates every edit.
public struct GatePolicyRegions {
    public let levels: [SecretGateProtection]
    public let columnCount: Int
    public let allowEnd: Int
    public let denyStart: Int
    public init(tool: GatePolicyTool, protection: SecretGateProtection, denial: SecretGateProtection?) {
        let levels = Self.levels(for: tool)
        self.levels = levels
        columnCount = levels.count + (tool != .ssh ? 1 : 0)
        allowEnd = levels.firstIndex(of: protection).map { $0 + 1 } ?? ((tool != .ssh && tool != .gh) && protection == .readOnlyAndLocalWrites ? 1 : 0)
        denyStart = denial == .unknownOnly ? (tool != .ssh ? levels.count : 0) : denial.map { levels.firstIndex(of: $0) ?? ((tool != .ssh && tool != .gh) && $0 == .readOnlyAndLocalWrites ? 1 : 0) } ?? columnCount
    }
    public static func levels(for tool: GatePolicyTool) -> [SecretGateProtection] {
        switch tool {
        case .keyring: [.fullIncludingSecretDumps]
        case .gh: [.readOnly, .readOnlyAndLocalWrites, .fullExceptSecretDumps, .fullIncludingSecretDumps]
        case .aws, .az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly, .cf, .gcloud: [.readOnly, .fullExceptSecretDumps, .fullIncludingSecretDumps]
        case .ssh: GateConfiguration.sshLevels
        }
    }
    public static func title(_ level: SecretGateProtection, tool: GatePolicyTool) -> String {
        if tool == .ssh {
            switch level {
            case .readOnly: return "Git reads"
            case .fullExceptSecretDumps: return "Git pushes"
            case .fullIncludingSecretDumps: return "Other SSH"
            default: return level.title
            }
        }
        if level == .fullIncludingSecretDumps { return tool == .aws ? "Elevated Secret Application" : "Secret Disclosure" }
        return level == .unknownOnly ? "Unknown" : level.title
    }
    public func snappedBoundary(fraction: Double) -> Int {
        guard fraction.isFinite else { return 0 }
        return Int((min(1, max(0, fraction)) * Double(columnCount)).rounded())
    }
    public func protection(at boundary: Int) -> SecretGateProtection {
        boundary <= 0 ? .noAccess : levels[min(boundary, levels.count) - 1]
    }
    public func denial(at boundary: Int) -> SecretGateProtection? {
        if boundary >= columnCount { return nil }
        if boundary == levels.count { return .unknownOnly }
        return boundary <= 0 ? .noAccess : levels[boundary]
    }
}

/// Field-only drafts preserve inheritance and unrelated runtime/provenance settings.
public enum GatePolicyChange: Equatable, Sendable {
    case access(SecretGateProtection)
    case denial(SecretGateProtection?)
    public func applying(to original: LauncherRule) -> LauncherRule {
        var rule = original
        switch self {
        case .access(let value): rule.access = value
        case .denial(let value): rule.denial = value
        }
        return rule
    }
}
