import Foundation

// The helper applies one reviewed rule, never a replacement policy supplied by UI.
public struct GateEdit: Codable, Sendable {
    public let revision: UUID
    public let launcher: String?
    public var remove: Bool?
    public var launcherSettingsRevision: UUID?
    public let rule: LauncherRule
    public init(revision: UUID, launcher: String?, rule: LauncherRule) {
        self.revision = revision; self.launcher = launcher; self.rule = rule
    }
    public func applying(to policy: GateConfiguration, for evidence: ExecutionEvidence) throws -> GateConfiguration {
        guard let launcher, evidence.configurableParents.contains(where: { $0.requirement == launcher }) else {
            throw AuthorizationFailure("Choose a verified parent of this request.")
        }
        return try applying(to: policy, requiredLauncher: launcher)
    }

    public func applying(to policy: GateConfiguration, requiredLauncher: String? = nil) throws -> GateConfiguration {
        guard revision == policy.revision,
              requiredLauncher == nil || launcher == requiredLauncher else {
            throw AuthorizationFailure("The gate or reviewed Launcher changed.")
        }
        var rules = policy.launchers
        if remove == true {
            guard requiredLauncher == nil, let launcher else { throw AuthorizationFailure("Invalid launcher removal.") }
            rules.removeValue(forKey: launcher)
        } else if let launcher {
            guard rule.access != nil else { throw AuthorizationFailure("Choose an automatic access level.") }
            var next = rule
            next.runtime = rules[launcher]?.runtime ?? .hardened
            next.allowDetachedProcesses = rules[launcher]?.allowDetachedProcesses ?? false
            rules[launcher] = next
        }
        else {
            guard rule.access != nil, !rule.allowDetachedProcesses, rule.runtime == .hardened else {
                throw AuthorizationFailure("Invalid default policy.")
            }
        }
        let updated = GateConfiguration(defaultAccess: launcher == nil ? rule.access! : policy.defaultAccess,
            defaultDenial: launcher == nil ? rule.denial : policy.defaultDenial,
            launchers: rules, requireTouchID: policy.requireTouchID,
            legacyLauncherKeys: (policy.legacyLauncherKeys ?? []).subtracting([launcher].compactMap { $0 }))
        try updated.validate()
        return updated
    }
}

extension Array where Element == GateEdit {
    public func applying(to policy: GateConfiguration) throws -> GateConfiguration {
        guard let first else { throw AuthorizationFailure("No gate changes to save.") }
        if count == 1 { return try first.applying(to: policy) }
        var next = policy
        var seen = Set<String?>()
        for edit in self {
            guard edit.revision == policy.revision, edit.remove != true, seen.insert(edit.launcher).inserted else {
                throw AuthorizationFailure("Invalid or stale gate changes.")
            }
            next = try GateEdit(revision: next.revision, launcher: edit.launcher, rule: edit.rule).applying(to: next)
        }
        return next
    }
}
