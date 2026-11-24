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
        guard Self.levels.contains(defaultAccess), Self.validDenial(defaultDenial), launchers.count <= 256,
              launchers.allSatisfy({ requirement, rule in
                  !requirement.isEmpty && requirement.utf8.count <= 8192 && rule.runtime != .legacyUnchecked
                    && (rule.access.map(Self.levels.contains) ?? true) && Self.validDenial(rule.denial)
              }) else { throw AuthorizationFailure("Invalid gate configuration.") }
    }
    private static func validDenial(_ value: SecretGateProtection?) -> Bool {
        value.map { levels.contains($0) || $0 == .unknownOnly } ?? true
    }
    public var defaultRule: LauncherRule {
        LauncherRule(access: defaultAccess, denial: defaultDenial, runtime: .hardened)
    }

    // Enrollment and its initial policy are saved together in launcher settings.
    // Subsequent gate edits take precedence over that starting point.
    public func includingEnrollments(in settings: LauncherSettings, gate: String) -> Self {
        var result = self
        for (id, prefs) in settings.launchers where prefs.toolReferences.contains(gate) && result.launchers[id] == nil {
            result.launchers[id] = prefs.initialPolicies?[gate] ?? defaultRule
        }
        for (id, rule) in result.launchers where rule.access == nil {
            result.launchers[id]?.access = defaultAccess
        }
        return result
    }

    public func orderedLaunchers(_ candidates: [VerifiedLauncher]) -> [VerifiedLauncher] {
        // An endorsed parent identity and the helper's own identity describe
        // the same live execution. Only an explicit helper row overrides it.
        guard let parent = candidates.first, let helperID = parent.endorsedHelperRequirement,
              launchers[helperID] != nil,
              let index = candidates.firstIndex(where: { $0.execution == parent.execution && $0.requirement == helperID })
        else { return candidates }
        var ordered = candidates
        ordered.insert(ordered.remove(at: index), at: 0)
        return ordered
    }

    public func decision(for request: CredentialRequest, launchers resolved: [VerifiedLauncher]? = nil) -> GateDecision {
        guard request.operation == .use else { return .approvalRequired }
        let launcher = orderedLaunchers(resolved ?? request.evidence.launchers).first
        let rule = launcher.flatMap { launchers[$0.requirement] } ?? defaultRule
        if let denial = rule.denial, Self.denies(request.classification, threshold: denial) { return .deny }
        guard let launcher, request.evidence.admitsLauncher(launcher, legacyRule: rule) else { return .approvalRequired }
        return (rule.access ?? .noAccess).allows(request.classification) ? .allow : .approvalRequired
    }
    public func permitsDetached(_ launcher: VerifiedLauncher, evidence: ExecutionEvidence) -> Bool {
        evidence.kind != .sshClient && (evidence.settings.launchers[launcher.requirement]?.detached ?? launchers[launcher.requirement]?.allowDetachedProcesses ?? false)
    }

    public static func denies(_ classification: SecretGateRequestClassification, threshold: SecretGateProtection) -> Bool {
        if threshold == .unknownOnly { return classification == .unknown }
        guard let index = levels.firstIndex(of: threshold), index > 0 else { return true }
        return !levels[index - 1].allows(classification)
    }
}

public enum GateDecision: Sendable { case allow, deny, approvalRequired }

extension GateConfiguration {
    public func validateSSH() throws {
        try validate()
        let access: [SecretGateProtection] = [.noAccess, .fullExceptSecretDumps]
        guard access.contains(defaultAccess), defaultDenial == nil || defaultDenial == .noAccess,
              launchers.values.allSatisfy({ ($0.access.map(access.contains) ?? true) && ($0.denial == nil || $0.denial == .noAccess) && !$0.allowDetachedProcesses }) else {
            throw AuthorizationFailure("SSH policies support Approval Required, Allow Authentication, or Deny, with live ancestry required.")
        }
    }
}

extension GateConfiguration {
    public func validateGPG() throws {
        try validate()
        let access: [SecretGateProtection] = [.noAccess, .readOnlyAndLocalWrites]
        guard access.contains(defaultAccess), defaultDenial == nil || defaultDenial == .noAccess,
              launchers.values.allSatisfy({ ($0.access.map(access.contains) ?? true) && ($0.denial == nil || $0.denial == .noAccess) }) else {
            throw AuthorizationFailure("GPG policies support Approval Required, Allow Signing, or Deny.")
        }
    }
}

extension ExecutionEvidence {
    public func admitsLauncher(_ launcher: VerifiedLauncher, legacyRule: LauncherRule? = nil) -> Bool {
        guard launchers.contains(launcher) || (kind != .sshClient && (settings.launchers[launcher.requirement]?.detached ?? legacyRule?.allowDetachedProcesses ?? false)) else { return false }
        if launcher.runtime == .protectedInstallation {
            let path = launcher.execution.path
            return launcher.requirement == ProtectedLauncher.key(for: path)
                && settings.launchers[launcher.requirement]?.path == path
        }
        let requirement: LauncherRuntimeRequirement
        if let allowed = settings.launchers[launcher.requirement]?.allowLibraryValidationDisabled {
            requirement = allowed ? .hardenedAllowingLibraryValidationDisabled : .hardened
        } else {
            requirement = legacyRule?.runtime ?? .hardened
        }
        return requirement.allows(launcher.runtime)
    }
}
