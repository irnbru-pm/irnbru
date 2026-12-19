import Foundation

// Memory-only provenance. It cannot be recreated from paths, task IDs, or an IPC claim.
public struct RetainedProvenance {
    private var records: [ProcessExecution: [VerifiedLauncher]] = [:]
    private var revision: UUID?
    public init() {}
    public mutating func remember(_ evidence: ExecutionEvidence, launchers: [VerifiedLauncher], isLive: (ProcessExecution) -> Bool = { (try? $0.validate()) != nil }) {
        if revision != evidence.settings.revision { records.removeAll(); revision = evidence.settings.revision }
        records = records.filter { isLive($0.key) }
        guard evidence.intermediary == nil, evidence.launcherVerificationFailure == nil, let origin = launchers.first else { return }
        for execution in [evidence.target] + evidence.ancestors {
            if isLive(execution) { records[execution] = launchers }
            if execution == origin.execution { break }
        }
    }
    public mutating func resolve(_ evidence: ExecutionEvidence, isLive: (ProcessExecution) -> Bool = { (try? $0.validate()) != nil }) -> [VerifiedLauncher] {
        if revision != evidence.settings.revision { records.removeAll(); revision = evidence.settings.revision }
        records = records.filter { isLive($0.key) }
        var result = evidence.launchers
        guard evidence.intermediary == nil, evidence.launcherInheritanceBlocked == nil else { return result }
        for execution in [evidence.target] + evidence.ancestors {
            guard let retained = records[execution] else { continue }
            for launcher in retained where !result.contains(where: { $0.requirement == launcher.requirement }) { result.append(launcher) }
            break
        }
        return result
    }
}

public struct TemporaryDenial: Codable, Identifiable, Sendable {
    public let id: UUID
    public let launcher: String
    public let name: String
    public let threshold: SecretGateProtection
    public let deadline: TimeInterval

    public func message(for tool: CredentialTool) -> String {
        "A two-minute denial is active for " + name + ". Retry after it expires, or open "
            + tool.title + " → Execution Control in IrnBru and choose End beside the temporary denial."
    }
}

public struct LauncherDenials {
    private var denials: [TemporaryDenial] = []
    private var prompts: [String: [TimeInterval]] = [:]
    private static let origin = ContinuousClock.now
    public static var now: TimeInterval {
        let d = origin.duration(to: .now).components
        return Double(d.seconds) + Double(d.attoseconds) / 1e18
    }
    public init() {}
    public mutating func presented(_ launcher: String, now: TimeInterval = Self.now) -> Bool {
        let recent = (prompts[launcher] ?? []).filter { $0 >= now - 30 }
        prompts[launcher] = Array((recent + [now]).suffix(2))
        return !recent.isEmpty
    }
    public mutating func deny(launcher: String, name: String, classification: SecretGateRequestClassification, now: TimeInterval = Self.now) {
        let threshold = GateConfiguration.levels.first { $0.allows(classification) } ?? .unknownOnly
        denials.removeAll { $0.deadline <= now || ($0.launcher == launcher && $0.threshold == threshold) }
        denials.append(TemporaryDenial(id: UUID(), launcher: launcher, name: name, threshold: threshold, deadline: now + 120))
        prompts.removeValue(forKey: launcher)
    }
    public func denies(launchers: [VerifiedLauncher], classification: SecretGateRequestClassification, now: TimeInterval = Self.now) -> Bool {
        matching(launchers: launchers, classification: classification, now: now) != nil
    }
    public func matching(launchers: [VerifiedLauncher], classification: SecretGateRequestClassification, now: TimeInterval = Self.now) -> TemporaryDenial? {
        denials.first { denial in denial.deadline > now && launchers.contains { $0.requirement == denial.launcher } && GateConfiguration.denies(classification, threshold: denial.threshold) }
    }
    public func active(now: TimeInterval = Self.now) -> [TemporaryDenial] { denials.filter { $0.deadline > now } }
    public mutating func cancel(_ id: UUID) { denials.removeAll { $0.id == id } }
}
