import CryptoKit
import Foundation

public enum AgentProvider: String, Hashable, Sendable {
    case codex
    case claudeCode

    public var environmentVariable: String {
        switch self {
        case .codex: "CODEX_THREAD_ID"
        case .claudeCode: "CLAUDE_CODE_SESSION_ID"
        }
    }

    public var taskLabel: String {
        switch self {
        case .codex: "Codex task"
        case .claudeCode: "Claude session"
        }
    }
}

public struct AgentTaskContext: Hashable, Sendable {
    public let provider: AgentProvider
    public let id: UUID

    public init(provider: AgentProvider, id: UUID) {
        self.provider = provider
        self.id = id
    }

    public init?(environment: [String: String]) {
        let present = AgentProvider.allCases.compactMap { provider in
            environment[provider.environmentVariable].map { (provider, $0) }
        }
        guard present.count == 1,
              let id = UUID(uuidString: present[0].1),
              id.uuidString.caseInsensitiveCompare(present[0].1) == .orderedSame
        else { return nil }
        self = Self(provider: present[0].0, id: id)
    }

    public var abbreviatedID: String { abbreviatedID(among: []) }

    package func abbreviatedID(among tasks: Set<AgentTaskContext>) -> String {
        let uuid = id.uuidString
        let prefix = uuid.prefix(4)
        var length = 4
        for other in tasks where other.provider == provider && other.id != id {
            let peer = other.id.uuidString
            guard peer.hasPrefix(prefix) else { continue }
            while uuid.suffix(length) == peer.suffix(length) {
                length += 1
            }
        }
        guard prefix.count + length + 1 < uuid.count else { return uuid }
        return "\(prefix)…\(uuid.suffix(length))"
    }
}

extension AgentProvider: CaseIterable {}

public func operationClassificationTitle(
    _ classification: SecretGateRequestClassification
) -> String {
    switch classification {
    case .readOnly: "Read Only"
    case .localWrite: "Local Write"
    case .update: "Homebrew Update"
    case .mutating: "Local Write, System Write, Remote Write, or a combination"
    case .secretDump: "Elevated Secret Application or Secret Disclosure"
    case .unknown: "Unknown"
    }
}

extension SecretGateRequestClassification {
    package var permitsApprovalWindow: Bool { self != .unknown }
}

// All reads and mutations run on the helper's authorization actor.
package struct ApprovalWindowScope: Equatable {
    package var launcher: VerifiedLauncher
    package var gate: String
    package var policyRevision: UUID
    package var machineRevision: UUID?
    package var launcherSettingsRevision: UUID?
    package var task: AgentTaskContext?
    package var classification: SecretGateRequestClassification
    package var credential: String
    package var credentialRevision: UUID?
    package var awsChain: AWSProfileChain?
    package var destinations: [String?]

    package var operation: CredentialOperation = .use
    package var gitSSH: GitSSHOperation?
    package var commandDigest: Data?
    package var scriptProcesses: [ProcessExecution] = []
    package var scriptRevisions: [UUID] = []
    package var serviceGeneration: UUID?
    // Bind the protected endpoint, never the individual invocation PID.
    package struct Endpoint: Equatable {
        let kind: ManagedTarget
        let path: String
        let codeHash: Data
        let gitPaths: [String]
        let claudeTransport: Bool

        package init(_ evidence: ExecutionEvidence) {
            kind = evidence.kind
            path = evidence.target.path
            codeHash = evidence.targetCodeHash
            gitPaths = evidence.ancestors.filter(evidence.verifiedGitParents.contains).map(\.path)
            claudeTransport = evidence.claudeGitShell != nil
        }
    }
    package var endpoint: Endpoint?

    func validateProcesses() throws {
        try launcher.execution.validate()
        try scriptProcesses.forEach { try $0.validate() }
    }

    package func covers(_ request: Self) -> Bool {
        if self == request { return true }
        // SSH signing is always .mutating. Only the verified Git transport service may differ.
        guard operation == .use, isSSHAgentGateID(gate), let push = gitSSH, push.isPush,
              let read = request.gitSSH, read.service == "git-upload-pack" || read.service == "git-upload-archive",
              push.destination == read.destination, push.repository == read.repository else { return false }
        var equivalent = request
        equivalent.gitSSH = push
        return self == equivalent
    }

    package mutating func bindOperation(_ request: CredentialRequest) throws {
        operation = request.operation
        gitSSH = request.gitSSH
        endpoint = Endpoint(request.evidence)
        if request.classification == .secretDump {
            let command = [request.evidence.target.path] + request.evidence.arguments
            commandDigest = Data(SHA256.hash(data: try JSONEncoder().encode(command)))
        } else {
            commandDigest = nil
        }
    }

    package init(launcher: VerifiedLauncher, gate: String, policyRevision: UUID, machineRevision: UUID?,
                  launcherSettingsRevision: UUID?, task: AgentTaskContext?, classification: SecretGateRequestClassification,
                  credential: String, credentialRevision: UUID?, awsChain: AWSProfileChain?, destinations: [String?]) {
        self.launcher = launcher
        self.gate = gate
        self.policyRevision = policyRevision
        self.machineRevision = machineRevision
        self.launcherSettingsRevision = launcherSettingsRevision
        self.task = task
        self.classification = classification
        self.credential = credential
        self.credentialRevision = credentialRevision
        self.awsChain = awsChain
        self.destinations = destinations
    }
}

// Keep task identities local to the helper until all visible grants are known.
package struct ActiveGrant: Equatable, Sendable {
    package init(id: UUID, title: String, task: AgentTaskContext?, remaining: Int) {
        self.id = id
        self.title = title
        self.task = task
        self.remaining = remaining
    }

    package let id: UUID
    let title: String
    let task: AgentTaskContext?
    let remaining: Int
}

extension Array where Element == ActiveGrant {
    package func summaries() -> [GrantSummary] {
        let tasks = Set(compactMap(\.task))
        return map { grant in
            let suffix = grant.task.map { " · \($0.provider.taskLabel) \($0.abbreviatedID(among: tasks))" } ?? ""
            return GrantSummary(id: grant.id, name: grant.title + suffix, remaining: grant.remaining)
        }
    }
}

package struct ApprovalWindows {
    private struct Window {
        var scope: ApprovalWindowScope
        var deadline: ContinuousClock.Instant
        let title: String
    }
    private var windows: [UUID: Window] = [:]

    package let duration: ApprovalDuration

    package init(duration: ApprovalDuration = .standard) { self.duration = duration }

    package func allows(_ scope: ApprovalWindowScope, now: ContinuousClock.Instant = .now) -> Bool {
        matching(scope, now: now) != nil
    }

    package func matching(_ scope: ApprovalWindowScope, now: ContinuousClock.Instant = .now) -> UUID? {
        windows.first { $0.value.deadline > now && $0.value.scope.covers(scope) }?.key
    }

    @discardableResult
    package mutating func open(_ scope: ApprovalWindowScope, title: String, id: UUID = UUID(), now: ContinuousClock.Instant = .now) -> Bool {
        guard scope.classification.permitsApprovalWindow else { return false }
        if let existing = matching(scope, now: now) {
            renew(existing, now: now)
            return false
        }
        if scope.gitSSH?.isPush == true {
            // Retire narrower grants so ending this grant cannot reveal a separate read timer.
            windows = windows.filter { !scope.covers($0.value.scope) }
        }
        windows[id] = Window(scope: scope, deadline: now + duration.interval, title: title)
        return true
    }

    package mutating func renew(_ id: UUID, now: ContinuousClock.Instant = .now) {
        guard let window = windows[id], window.deadline > now else { return }
        windows[id]?.deadline = now + duration.interval
    }

    package mutating func updateCredentialRevision(for id: UUID, to revision: UUID?) {
        windows[id]?.scope.credentialRevision = revision
    }

    package mutating func end(gate: String) {
        windows = windows.filter { $0.value.scope.gate != gate }
    }

    package mutating func end(_ id: UUID) { windows.removeValue(forKey: id) }

    package mutating func summaries(now: ContinuousClock.Instant = .now) -> [GrantSummary] {
        activeGrants(now: now).summaries()
    }

    package mutating func activeGrants(now: ContinuousClock.Instant = .now) -> [ActiveGrant] {
        windows = windows.filter { $0.value.deadline > now && (try? $0.value.scope.validateProcesses()) != nil }
        return windows.map { id, window in
            let remaining = now.duration(to: window.deadline).components
            return ActiveGrant(id: id, title: window.title, task: window.scope.task, remaining: Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
        }.sorted { ($0.remaining, $0.title, $0.id.uuidString) < ($1.remaining, $1.title, $1.id.uuidString) }
    }
}
