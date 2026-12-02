import Foundation

public struct ApprovalLauncher: Equatable, Codable, Sendable {
    public let requirement: String
    public let name: String
    public let pid: Int32
}

extension ExecutionEvidence {
    public var configurableParents: [ApprovalLauncher] {
        var seen = Set<String>()
        return launchers.compactMap { launcher in
            guard ancestors.contains(launcher.execution), launcher.execution != target,
                  seen.insert(launcher.requirement).inserted else { return nil }
            return ApprovalLauncher(requirement: launcher.requirement, name: launcher.name, pid: launcher.execution.pid)
        }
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
    public var approvalReason: String?
    public var signingKeyName: String?
    public var launcherRequirement: String? = nil
    public var configurableParents: [ApprovalLauncher]?
    public var launcherRuntime: LauncherRuntimeRequirement? = nil
    public var sshKeyWindowNotice: String?
    public var opensWindowByDefault: Bool { remembersApproval && sshKeyWindowNotice == nil && launcherRuntime == .hardened }
    public var offersWindowChoice: Bool { remembersApproval && !opensWindowByDefault }
    public var primaryAllowTitle: String { opensWindowByDefault ? "Allow" : "Allow once" }
    public var primaryAllowAction: String { opensWindowByDefault ? "allowTwoMinutes" : "allowOnce" }

    public var windowNotice: String? {
        if let sshKeyWindowNotice {
            if launcherRuntime == .hardenedAllowingLibraryValidationDisabled {
                return sshKeyWindowNotice + "\n\n" + libraryValidationNotice
            }
            if launcherRuntime == .protectedInstallation {
                return sshKeyWindowNotice + "\n\nIrnBru verified this launcher by its protected installation path."
            }
            return sshKeyWindowNotice
        }
        if opensWindowByDefault { return "Allow remembers matching requests from this launcher process for 2 minutes." }
        if offersWindowChoice, launcherRuntime == .protectedInstallation {
            return "IrnBru verified this launcher by its protected installation path. Choose whether to allow one request or matching requests for 2 minutes."
        }
        if launcherRuntime == .hardenedAllowingLibraryValidationDisabled {
            let caveat = libraryValidationNotice
            return remembersApproval ? caveat + " A 2-minute approval lets it repeat matching requests until the window expires." : caveat
        }
        return remembersApproval ? "A 2-minute approval covers matching requests from this launcher process." : nil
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
