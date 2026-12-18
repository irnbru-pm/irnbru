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
    public var legacyLauncherKeys: Set<String>?
    public var requireTouchID: Bool
    public init(defaultAccess: SecretGateProtection = .readOnly, defaultDenial: SecretGateProtection? = nil,
                launchers: [String: LauncherRule] = [:], requireTouchID: Bool = false, legacyLauncherKeys: Set<String> = []) {
        self.legacyLauncherKeys = legacyLauncherKeys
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

    public mutating func upgradeLauncherKeys(in settings: LauncherSettings) {
        let oldKeys = legacyLauncherKeys ?? Set(launchers.keys)
        let oldRules = launchers.filter { oldKeys.contains($0.key) }
        let upgraded = settings.upgradedKeys(oldRules)
        launchers = launchers.filter { !oldKeys.contains($0.key) }.merging(upgraded) { current, _ in current }
        legacyLauncherKeys = oldKeys.intersection(upgraded.keys)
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
        if let execution = candidates.first?.applePythonIntermediary,
           let index = candidates.firstIndex(where: {
               $0.execution == execution && (launchers[$0.requirement] != nil || legacyRule(for: $0) != nil)
           }) {
            var ordered = candidates
            ordered.insert(ordered.remove(at: index), at: 0)
            return ordered
        }
        // An endorsed parent identity and the helper's own identity describe
        // the same live execution. Only an explicit helper row overrides it.
        guard let parent = candidates.first, let helperID = parent.endorsedHelperRequirement,
              let index = candidates.firstIndex(where: { $0.execution == parent.execution && ($0.requirement == helperID || $0.individualToolKey == helperID) })
        else { return candidates }
        let legacy = legacyRule(for: candidates[index])
        guard launchers[helperID] != nil || launchers[candidates[index].requirement] != nil || legacy != nil else { return candidates }
        var ordered = candidates
        ordered.insert(ordered.remove(at: index), at: 0)
        return ordered
    }

    private func legacyRule(for launcher: VerifiedLauncher) -> LauncherRule? {
        guard let id = launcher.legacyRequirement, legacyLauncherKeys?.contains(id) == true else { return nil }
        return launchers[id]
    }

    public func decision(for request: CredentialRequest, launchers resolved: [VerifiedLauncher]? = nil) -> GateDecision {
        evaluation(for: request, launchers: resolved).decision
    }

    public func evaluation(for request: CredentialRequest, launchers resolved: [VerifiedLauncher]? = nil, gitPermission: ScriptCapabilityDecision = .ordinaryPolicy) -> (decision: GateDecision, reason: String?) {
        guard request.operation == .use else {
            return (.approvalRequired, "Saving or deleting a credential always requires approval.")
        }
        let candidates = orderedLaunchers(resolved ?? request.evidence.launchers)
        let launcher = candidates.first
        let configured = launcher.flatMap { launchers[$0.requirement] }
        let rule = configured ?? defaultRule
        // SSH levels describe the transport's authority. The signing request itself
        // keeps its authentication classification for script scopes and temporary denials.
        let sshLevel = request.gitSSH.map { $0.classification == .readOnly ? 0 : 1 } ?? 2
        func permits(_ access: SecretGateProtection) -> Bool {
            guard request.tool == .ssh else { return access.allows(request.classification) }
            return Self.sshLevels.firstIndex(of: access).map { sshLevel <= $0 } ?? false
        }
        func denies(_ threshold: SecretGateProtection) -> Bool {
            guard request.tool == .ssh else { return Self.denies(request.classification, threshold: threshold) }
            return Self.sshLevels.firstIndex(of: threshold).map { sshLevel >= $0 } ?? true
        }
        if let denial = rule.denial, denies(denial) {
            let row = configured == nil ? "Default Policy" : (launcher?.name ?? "Default Policy")
            return (.deny, Self.denialReason(request, threshold: denial, row: row))
        }
        if let launcher, let key = launcher.individualToolKey, let individual = launchers[key] {
            if let denial = individual.denial, denies(denial) {
                return (.deny, Self.denialReason(request, threshold: denial, row: launcher.name))
            }
            if !permits(individual.access ?? defaultAccess) {
                return (.approvalRequired, "The saved rule for this individual executable requires approval.")
            }
        }
        if configured == nil, let launcher, let legacy = legacyRule(for: launcher) {
            if let denial = legacy.denial, denies(denial) {
                return (.deny, Self.denialReason(request, threshold: denial, row: "the saved signer rule for " + launcher.name))
            }
            return (.approvalRequired, "The saved gate rule identifies the signer but does not identify this executable. Review the rule for \(launcher.name).")
        }
        if let failure = request.evidence.launcherVerificationFailure { return (.approvalRequired, failure) }
        if request.gitSSH != nil, gitPermission == .allow { return (.allow, nil) }
        guard let launcher else {
            return (.approvalRequired, request.evidence.launcherInheritanceBlocked ?? "IrnBru could not verify a launcher for this request.")
        }

        var reasons: [String] = []
        if let reason = request.evidence.launcherAdmissionFailure(launcher, legacyRule: rule) {
            reasons.append(reason)
        }
        if !permits(rule.access ?? .noAccess) {
            let operation = request.tool == .ssh ? (request.gitSSH?.title ?? "Other SSH") : operationClassificationTitle(request.classification)
            if configured != nil {
                reasons.append("The gate rule for \(launcher.name) (\(launcher.identifier)) requires approval for \(operation).")
            } else {
                reasons.append("\(launcher.name) (\(launcher.identifier)) uses Default Policy, which requires approval for \(operation).")
                if let parent = candidates.dropFirst().first(where: { request.evidence.launchers.contains($0) && launchers[$0.requirement]?.access.map(permits) == true }) {
                    let prefs = request.evidence.settings.launchers[parent.requirement]
                    if let prefs, prefs.selectedHelpers?[launcher.requirement] != nil,
                       let bundle = parent.bundlePath, !launcher.execution.path.hasPrefix(bundle + "/"),
                       prefs.selectedHelpers?[launcher.requirement]?.allowOutsideBundle != true {
                        reasons.append("\(launcher.name) is selected under \(parent.name), but runs outside its bundle. Review “Allow this helper outside its parent bundle”.")
                    } else {
                        reasons.append("\(parent.name)’s rule applies to its verified helpers. Review its helper list or configure \(launcher.name) separately.")
                    }
                }
            }
        }
        return reasons.isEmpty ? (.allow, nil) : (.approvalRequired, reasons.joined(separator: " "))
    }
    public func permitsDetached(_ launcher: VerifiedLauncher, evidence: ExecutionEvidence) -> Bool {
        evidence.kind != .sshClient && (evidence.settings.launchers[launcher.requirement]?.detached ?? launchers[launcher.requirement]?.allowDetachedProcesses ?? false)
    }

    private static func denialReason(_ request: CredentialRequest, threshold: SecretGateProtection, row: String) -> String {
        if request.tool == .ssh {
            return "The rule for " + row + " denies " + (request.gitSSH?.title ?? "Other SSH") + " with this key."
        }
        let blocked: String
        switch threshold {
        case .noAccess, .readOnly: blocked = "all operations"
        case .readOnlyAndLocalWrites: blocked = "local writes and higher levels"
        case .fullExceptSecretDumps: blocked = "writes and higher levels"
        case .fullIncludingSecretDumps: blocked = "elevated use, disclosure, and unknown operations"
        case .unknownOnly: blocked = "unknown operations"
        case .readOnlyAndUpdates: blocked = "this operation"
        }
        return request.classificationExplanation + " The rule for " + row + " denies " + blocked
            + ". To prompt for this class of operation, open " + request.tool.title
            + " → Execution Control in IrnBru, move its column into Approval Required, and save."
    }

    public static func denies(_ classification: SecretGateRequestClassification, threshold: SecretGateProtection) -> Bool {
        if threshold == .unknownOnly { return classification == .unknown }
        guard let index = levels.firstIndex(of: threshold), index > 0 else { return true }
        return !levels[index - 1].allows(classification)
    }
}

public enum GateDecision: Sendable { case allow, deny, approvalRequired }

extension GateConfiguration {
    public static let sshLevels: [SecretGateProtection] = [.readOnly, .fullExceptSecretDumps, .fullIncludingSecretDumps]

    public func validateSSH() throws {
        try validate()
        let access = [.noAccess] + Self.sshLevels
        guard access.contains(defaultAccess), defaultDenial.map(access.contains) ?? true,
              launchers.values.allSatisfy({ ($0.access.map(access.contains) ?? true) && ($0.denial.map(access.contains) ?? true) && !$0.allowDetachedProcesses }) else {
            throw AuthorizationFailure("Choose a Git reads, Git pushes, or Other SSH boundary. SSH requires a live launcher.")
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
        launcherAdmissionFailure(launcher, legacyRule: legacyRule) == nil
    }

    public func admitsApprovalWindow(_ launcher: VerifiedLauncher, legacyRule: LauncherRule?) -> Bool {
        let route = intermediaryRoute(to: launcher)
        // An unverified Git invocation stays process-bound and cannot be reused.
        if kind == .gpg, let route {
            for case let .process(execution) in route where URL(fileURLWithPath: execution.path).lastPathComponent == "git" {
                return false
            }
        }
        return (launchers.contains(launcher) || route != nil) && launcher.runtime.secretGateAdmissionRequirement != nil &&
            launcherAdmissionFailure(launcher, legacyRule: legacyRule, forApprovalWindow: true) == nil
    }

    public func launcherAdmissionFailure(_ launcher: VerifiedLauncher, legacyRule: LauncherRule? = nil) -> String? {
        launcherAdmissionFailure(launcher, legacyRule: legacyRule, forApprovalWindow: false)
    }

    private func launcherAdmissionFailure(_ launcher: VerifiedLauncher, legacyRule: LauncherRule?, forApprovalWindow: Bool) -> String? {
        if let launcherVerificationFailure { return launcherVerificationFailure }
        if launcher == launcherBehindIntermediary, !forApprovalWindow {
            return launcherInheritanceBlocked ?? "This launcher cannot inherit standing permissions through this process chain."
        }
        guard launchers.contains(launcher) || (forApprovalWindow && intermediaryRoute(to: launcher) != nil) ||
                (launcher.applePythonIntermediary == nil && kind != .sshClient && (settings.launchers[launcher.requirement]?.detached ?? legacyRule?.allowDetachedProcesses ?? false)) else {
            return kind == .sshClient ? "SSH requires a live launcher ancestor." : "\(launcher.name) is detached. Review Allow detached processes in Verified Launchers."
        }
        if let key = launcher.endorsedHelperRequirement {
            guard let helper = settings.launchers[launcher.requirement]?.selectedHelpers?[key] else {
                return "The helper endorsement has been removed."
            }
            guard helper.admits(launcher.runtime) else {
                return "Review the runtime exception for \(helper.name) under \(launcher.name) in Verified Launchers."
            }
            return nil
        }
        if launcher.runtime == .protectedInstallation {
            let path = launcher.execution.path
            let tool = ToolLauncher.bottle(at: URL(fileURLWithPath: path))
            let prefs = settings.launchers[launcher.requirement]
            let matches = (launcher.requirement == ProtectedLauncher.key(for: path) && prefs?.path == path)
                || (launcher.requirement == tool?.key && prefs?.protectedToolPath == path)
            return matches
                ? nil : "The executable path does not match the protected installation registered for \(launcher.name)."
        }
        guard launcher.runtime.allowsSecretGateAccess else { return launcher.runtime.exposureDescription }
        let requirement: LauncherRuntimeRequirement
        if let allowed = settings.launchers[launcher.requirement]?.allowLibraryValidationDisabled {
            requirement = allowed ? .hardenedAllowingLibraryValidationDisabled : .hardened
        } else {
            requirement = legacyRule?.runtime ?? .hardened
        }
        if requirement.allows(launcher.runtime) { return nil }
        if launcher.runtime == .hardenedWithLibraryValidationDisabled && requirement == .hardened {
            if forApprovalWindow { return nil }
            return "\(launcher.name) disables library validation. Its launcher policy requires library validation."
        }
        return "\(launcher.name) does not meet the configured runtime requirement."
    }
}
