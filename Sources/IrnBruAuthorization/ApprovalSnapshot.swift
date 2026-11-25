import Foundation

public struct ApprovalLauncher: Codable, Sendable {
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

public struct ApprovalSummary: Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let credential: String
    public let launcher: String
    public let classification: String
    public let details: String
    public var approvalReason: String?
    public var signingKeyName: String?
    public var launcherRequirement: String? = nil
    public var configurableParents: [ApprovalLauncher]?
    public var launcherRuntime: LauncherRuntimeRequirement? = nil
    public let canGrantTenMinutes: Bool
    public let canDenyTwoMinutes: Bool
    public init(id: UUID, title: String, credential: String, launcher: String, classification: String, details: String, canGrantTenMinutes: Bool, canDenyTwoMinutes: Bool) {
        self.id = id; self.title = title; self.credential = credential; self.launcher = launcher
        self.classification = classification; self.details = details
        self.canGrantTenMinutes = canGrantTenMinutes; self.canDenyTwoMinutes = canDenyTwoMinutes
    }
}
public struct ApprovalSnapshot: Codable, Sendable {
    public var grants: [GrantSummary] = []
    public var denials: [TemporaryDenial] = []
    public var listedLaunchers: Set<String>?
    public var policyLauncherIDs: Set<String> {
        (listedLaunchers ?? []).union(policy.launchers.keys)
    }
    public var launcherSettingsRevision: UUID?
    public var launcherNames: [String: String] = [:]
    public let requests: [ApprovalSummary]
    public var githubCredentials: [SecretSummary]?
    public var githubTokenReturns: [String: Int]?
    public var githubTrackingSince: Date?
    public let credentials: [String]
    public let policy: GateConfiguration
    public let error: String?
    public init(requests: [ApprovalSummary], credentials: [String], policy: GateConfiguration, error: String?) {
        self.requests = requests; self.credentials = credentials; self.policy = policy; self.error = error
    }
}

public struct GrantSummary: Codable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let task: String
    public let remaining: Double
    public let suspended: Bool
    public init(_ grant: TemporaryAccessGrantSnapshot) {
        id = grant.id; name = grant.launcherName
        task = grant.scope.agentTaskContext.provider.taskLabel + " " + grant.scope.agentTaskContext.abbreviatedID
        remaining = grant.remaining(wallNow: Date(), monotonicNow: ProcessInfo.processInfo.systemUptime)
        suspended = grant.isCountdownSuspended
    }
}
