import Foundation

public struct LauncherRule: Codable, Equatable, Sendable {
    public var access: SecretGateProtection?
    public var denial: SecretGateProtection?
    public var runtime: LauncherRuntimeRequirement
    public var allowDetachedProcesses: Bool
    public init(access: SecretGateProtection?, denial: SecretGateProtection? = nil, runtime: LauncherRuntimeRequirement, allowDetachedProcesses: Bool = false) {
        self.access = access; self.denial = denial; self.runtime = runtime
        self.allowDetachedProcesses = allowDetachedProcesses
    }
}

public struct GateConfiguration: Codable, Equatable, Sendable {
    public let revision: UUID
    public var defaultAccess: SecretGateProtection
    public var defaultDenial: SecretGateProtection?
    public var launchers: [String: LauncherRule]
    public var requireTouchID: Bool
    public init(defaultAccess: SecretGateProtection = .readOnly, defaultDenial: SecretGateProtection? = nil,
                launchers: [String: LauncherRule] = [:], requireTouchID: Bool = false) {
        revision = UUID(); self.defaultAccess = defaultAccess; self.defaultDenial = defaultDenial
        self.launchers = launchers; self.requireTouchID = requireTouchID
    }
    public static let levels: [SecretGateProtection] = [.noAccess, .readOnly, .readOnlyAndLocalWrites, .fullExceptSecretDumps, .fullIncludingSecretDumps]

    public func validate() throws {
        guard Self.levels.contains(defaultAccess), launchers.count <= 256,
              launchers.allSatisfy({ requirement, rule in
                  !requirement.isEmpty && requirement.utf8.count <= 8192 && rule.runtime != .legacyUnchecked
                    && (rule.access.map(Self.levels.contains) ?? true)
              }) else { throw AuthorizationFailure("Invalid gate configuration.") }
    }
    public func decision(for request: CredentialRequest) -> GateDecision {
        guard request.operation == .use else { return .approvalRequired }
        let classification = request.classification
        // An ancestor's explicit denial cannot be bypassed by a nearer Launcher.
        if let denial = defaultDenial, Self.denies(classification, threshold: denial) { return .deny }
        for launcher in request.evidence.launchers {
            if let denial = launchers[launcher.requirement]?.denial, Self.denies(classification, threshold: denial) { return .deny }
        }
        for launcher in request.evidence.launchers {
            guard let rule = launchers[launcher.requirement] else { continue }
            guard rule.runtime.allows(launcher.runtime) else { return .approvalRequired }
            return (rule.access ?? defaultAccess).allows(classification) ? .allow : .approvalRequired
        }
        guard request.evidence.launchers.contains(where: { $0.runtime.allowsSecretGateAccess }) else { return .approvalRequired }
        return defaultAccess.allows(classification) ? .allow : .approvalRequired
    }
    public static func denies(_ classification: SecretGateRequestClassification, threshold: SecretGateProtection) -> Bool {
        if threshold == .unknownOnly { return classification == .unknown }
        guard let index = levels.firstIndex(of: threshold), index > 0 else { return true }
        return !levels[index - 1].allows(classification)
    }
}

public enum GateDecision: Sendable { case allow, deny, approvalRequired }
