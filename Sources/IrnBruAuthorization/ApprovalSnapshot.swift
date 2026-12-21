import Foundation

public struct ApprovalLauncher: Equatable, Codable, Sendable {
    public let requirement: String
    public let name: String
    public let pid: Int32
    public let path: String
    public var bundlePath: String? = nil
}

extension ExecutionEvidence {
    public var configurableParents: [ApprovalLauncher] {
        var seen = Set<String>()
        return launchers.compactMap { launcher in
            guard ancestors.contains(launcher.execution), launcher.execution != target,
                  seen.insert(launcher.requirement).inserted else { return nil }
            return ApprovalLauncher(requirement: launcher.requirement, name: launcher.name, pid: launcher.execution.pid,
                                    path: launcher.execution.path, bundlePath: launcher.bundlePath)
        }
    }
}

public struct GPGKeyChoice: Codable, Equatable, Sendable {
    public let slot: Int
    public let label: String
    public let fingerprint: String
    package init(slot: Int, label: String, fingerprint: String) {
        self.slot = slot; self.label = label; self.fingerprint = fingerprint
    }
    private static let prefix = "selectSigningKey:"
    package var action: String { Self.prefix + String(slot) }
    package static func selection(_ action: String) -> Int? {
        guard action.hasPrefix(prefix) else { return nil }
        return Int(action.dropFirst(prefix.count))
    }
}

public struct ApprovalSummary: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let credential: String
    public let launcher: String
    public let classification: String
    public let details: String
    public var command: String?
    public var gitSSHDetails: String?
    package var gitPushWindow: Bool?
    public var approvalReason: String?
    public var signingKeyName: String?
    public var signingKeys: [GPGKeyChoice]?
    public var signingSlot: Int?
    public var launcherRequirement: String? = nil
    public var configurableParents: [ApprovalLauncher]?
    package var gatePolicyHint: GatePolicyHint?
    public var launcherRuntime: LauncherRuntimeRequirement? = nil
    public var sshKeyWindowNotice: String?
    package var intermediaryPath: String?
    package var intermediaryIdentity: IntermediaryIdentity?
    package static var intermediaryGuide: URL {
        Bundle.main.url(forResource: "Intermediaries", withExtension: "txt") ?? URL(string: "https://github.com/irnbru-pm/irnbru/blob/main/Docs/Integrations/intermediaries.md")!
    }
    package var disclosesGitHubToken: Bool?
    package var appleSignedIntermediary: Bool?
    package var defaultsToTrust: Bool {
        guard case .signed = intermediaryIdentity, intermediaryPath != nil else { return false }
        return appleSignedIntermediary == true
    }
    package var intermediaryName: String? {
        guard intermediaryIdentity != nil, let intermediaryPath else { return nil }
        return URL(fileURLWithPath: intermediaryPath).lastPathComponent
    }

    package var trustLabel: String? {
        intermediaryName.map { "Always Trust \($0) for \(launcher)" }
    }

    package var trustExplanation: String? {
        intermediaryName.map { "Scripts run through \($0) can use \(launcher)’s permissions in any project, sometimes without asking." }
    }

    package var trustIdentity: String? {
        guard let intermediaryPath, let intermediaryIdentity else { return nil }
        switch intermediaryIdentity {
        case .signed: return intermediaryPath + " · " + (defaultsToTrust ? "Apple " : "") + intermediaryIdentity.label
        case .protectedPath: return intermediaryIdentity.label
        }
    }

    package func approvalTitle(trusting: Bool) -> String {
        guard trusting, let name = intermediaryName else { return primaryAllowTitle }
        if name.count > 10 { return "Review Intermediary Trust…" }
        return primaryAllowTitle + " & Trust " + name + "…"
    }

    package var intermediaryWarning: String? {
        guard let name = intermediaryName, let intermediaryIdentity else { return nil }
        let scope = switch intermediaryIdentity {
        case .signed: "Matching signed copies at other paths also qualify."
        case .protectedPath: "Only this path qualifies. Root can replace its contents."
        }
        return "Approve this request once. Future scripts run by \(launcher) through \(name) may use its permissions across projects without asking. " + scope
    }
    public var hasUnendorsedIntermediary: Bool?
    public var approvalDuration: ApprovalDuration = .standard
    public var opensWindowByDefault: Bool { remembersApproval && sshKeyWindowNotice == nil && hasUnendorsedIntermediary != true && launcherRuntime == .hardened }
    public var offersWindowChoice: Bool { remembersApproval && hasUnendorsedIntermediary != true && !opensWindowByDefault }
    package var authenticationAction: String?
    public var primaryAllowTitle: String {
        if let authenticationAction { return authenticationAction }
        if !opensWindowByDefault, disclosesGitHubToken == true { return "Disclose Once" }
        return opensWindowByDefault ? "Allow" : "Allow Once"
    }
    public var primaryAllowAction: String { authenticationAction != nil ? "allowAuthentication" : opensWindowByDefault ? "allowTimed" : "allowOnce" }

    private var protectedExecutable: String?

    package mutating func describeLauncher(_ verified: VerifiedLauncher?) {
        launcherRuntime = verified?.runtime.secretGateAdmissionRequirement
        protectedExecutable = launcherRuntime == .protectedInstallation
            ? verified.map { URL(fileURLWithPath: $0.execution.path).lastPathComponent } : nil
    }

    private var protectedPathNotice: String {
        "IrnBru verified \(protectedExecutable ?? launcher) by its enrolled path. A root process can replace the executable at that path."
    }

    package var reusesCommandRead: Bool?

    public var windowNotice: String? {
        guard reusesCommandRead == true, !opensWindowByDefault else { return timedWindowNotice }
        let notice = intermediaryName == nil && disclosesGitHubToken != true
            ? "Allow Once covers identical credential reads by this running command for up to five minutes."
            : "This command can repeat the same read for up to five minutes."
        return [notice, timedWindowNotice].compactMap { $0 }.joined(separator: " ")
    }

    private var timedWindowNotice: String? {
        if intermediaryPath != nil {
            if launcherRuntime == .protectedInstallation { return protectedPathNotice }
            if launcherRuntime == .hardenedAllowingLibraryValidationDisabled { return libraryValidationNotice }
            return nil
        }
        if hasUnendorsedIntermediary == true {
            return "An intermediary prevents this command from using the parent app’s approvals. A new command needs a new decision."
        }
        let renewal = "Each successful matching use restarts the \(approvalDuration.rawValue)-minute timer."
        let keyNotice: String?
        if let sshKeyWindowNotice {
            keyNotice = sshKeyWindowNotice + " " + renewal
        } else if remembersApproval, gitPushWindow == true {
            let button = opensWindowByDefault ? "Allow" : approvalDuration.allowTitle
            keyNotice = "\(button) covers Git pushes and reads of this repository at this destination with the same key, launcher process and task. " + renewal
        } else if remembersApproval, let signingKeyName {
            let button = opensWindowByDefault ? "Allow" : approvalDuration.allowTitle
            let scope = "The same launcher process and any task ID must match."
            keyNotice = "\(button) lets this launcher sign additional data with \(signingKeyName), including commits or tags in other repositories. \(scope) \(renewal)"
        } else {
            keyNotice = nil
        }
        if let notice = keyNotice {
            if launcherRuntime == .hardenedAllowingLibraryValidationDisabled {
                return notice + "\n\n" + libraryValidationNotice
            }
            if launcherRuntime == .protectedInstallation {
                return notice + "\n\n" + protectedPathNotice
            }
            return notice
        }
        if opensWindowByDefault { return "Allow remembers matching requests from this launcher process. " + renewal }
        if launcherRuntime == .protectedInstallation {
            return offersWindowChoice ? protectedPathNotice + " A timed approval covers matching requests from this launcher process. " + renewal : protectedPathNotice
        }
        if launcherRuntime == .hardenedAllowingLibraryValidationDisabled {
            let caveat = libraryValidationNotice
            return remembersApproval ? caveat + " " + renewal : caveat
        }
        return remembersApproval ? "A timed approval covers matching requests from this launcher process. " + renewal : nil
    }
    private var libraryValidationNotice: String {
        "\(launcher) has library validation disabled. Code loaded into this process could use the approved credential access."
    }
    public let remembersApproval: Bool
    public let canDenyTwoMinutes: Bool
    public init(id: UUID, title: String, credential: String, launcher: String, classification: String, details: String, remembersApproval: Bool, canDenyTwoMinutes: Bool) {
        self.id = id; self.title = title; self.credential = credential; self.launcher = launcher
        self.classification = classification; self.details = details
        self.remembersApproval = remembersApproval; self.canDenyTwoMinutes = canDenyTwoMinutes
    }
}
public struct GateEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Outcome: String, Codable, Sendable {
        case allowed = "Allowed", denied = "Denied", cancelled = "Cancelled", error = "Error"
    }

    public let id: UUID
    public let date: Date
    public let gate: String
    public let outcome: Outcome
    public let operation: String
    public let launcher: String
    public let details: String

    public init(id: UUID = UUID(), gate: String, outcome: Outcome, operation: String, launcher: String, details: String) {
        self.id = id
        date = Date()
        self.gate = gate
        self.outcome = outcome
        self.operation = operation
        self.launcher = launcher
        self.details = details
    }
}

public struct ApprovalSnapshot: Codable, Sendable {
    public var selectedGate: String?
    public var authenticationRevision: UUID?
    public var requestPolicies: [UUID: GateConfiguration] = [:]
    public var history: [GateEvent]?
    public var grants: [GrantSummary] = []
    public var denials: [TemporaryDenial] = []
    public var listedLaunchers: Set<String>?
    public var policyLauncherIDs: Set<String> {
        (listedLaunchers ?? []).union(policy.launchers.keys)
    }
    public var launcherSettingsRevision: UUID?
    public var launcherNames: [String: String] = [:]
    public let requests: [ApprovalSummary]
    public var profileCredentials: [String: SecretSummary]?
    public var githubCredentials: [SecretSummary]?
    public var githubAccounts: [GitHubAccountRow]?
    public var githubTokenReturns: [String: Int]?
    public var githubTrackingSince: Date?
    public let credentials: [String]
    public let policy: GateConfiguration
    public let error: String?
    public init(requests: [ApprovalSummary], credentials: [String], policy: GateConfiguration, error: String?) {
        self.requests = requests; self.credentials = credentials; self.policy = policy; self.error = error
    }
}

public struct GrantSummary: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let remaining: Int
}
