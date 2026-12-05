import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func editsAreRevisionAndLauncherBound() throws {
    let policy = GateConfiguration()
    let edit = GateEdit(revision: policy.revision, launcher: "one", rule: LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened))
    let result = try edit.applying(to: policy, requiredLauncher: "one")
    #expect(result.revision != policy.revision)
    #expect(result.defaultAccess == policy.defaultAccess)
    #expect(result.launchers.count == 1)
    #expect(throws: (any Error).self) { try edit.applying(to: policy, requiredLauncher: "two") }
    #expect(throws: (any Error).self) { try edit.applying(to: result) }
    let defaults = GateEdit(revision: policy.revision, launcher: nil, rule: LauncherRule(access: .fullIncludingSecretDumps, runtime: .hardened))
    #expect(throws: (any Error).self) { try defaults.applying(to: policy, requiredLauncher: "one") }
}

@Test func invalidDenialsCannotWidenPolicy() {
    #expect(throws: (any Error).self) { try GateConfiguration(defaultDenial: .readOnlyAndUpdates).validate() }
}

@Test func denialNeedsRepeatPresentationAndExpiresContinuously() {
    var denials = LauncherDenials()
    let shown0 = denials.presented("one", now: 0)
    #expect(!shown0)
    let shown1 = denials.presented("one", now: 20)
    #expect(shown1)
    let shown2 = denials.presented("other", now: 20)
    #expect(!shown2)
    let shown3 = denials.presented("one", now: 60)
    #expect(!shown3)
    denials.deny(launcher: "one", name: "One", classification: .localWrite, now: 60)
    #expect(denials.active(now: 179).count == 1)
    #expect(denials.active(now: 180).isEmpty)
}

@Test func detachedProvenanceRequiresLiveExecutionAndExplicitRule() throws {
    let execution = try ProcessExecution.capture(getpid())
    let origin = VerifiedLauncher(execution: execution, identifier: "origin", requirement: "origin", runtime: .hardened, name: "Origin")
    let attached = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data([1]), ancestors: [], launchers: [origin], arguments: ["pr", "list"], workingDirectory: "/")
    let detached = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["pr", "list"], workingDirectory: "/")
    var provenance = RetainedProvenance()
    provenance.remember(attached, launchers: [origin], isLive: { _ in true })
    let resolved = provenance.resolve(detached, isLive: { _ in true })
    #expect(resolved == [origin])
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: detached)
    var policy = GateConfiguration(launchers: ["origin": LauncherRule(access: .readOnly, runtime: .hardened)])
    #expect(policy.decision(for: request, launchers: resolved) == .approvalRequired)
    policy.launchers["origin"]?.allowDetachedProcesses = true
    #expect(policy.decision(for: request, launchers: resolved) == .allow)
    let expired = provenance.resolve(detached, isLive: { _ in false })
    #expect(expired.isEmpty)
    #expect(policy.decision(for: request, launchers: expired) == .approvalRequired)
}

@Test func temporaryDenialsCoverAncestorsAtThresholdOnly() throws {
    let execution = try ProcessExecution.capture(getpid())
    let origin = VerifiedLauncher(execution: execution, identifier: "origin", requirement: "origin", runtime: .hardened, name: "Origin")
    var denials = LauncherDenials()
    denials.deny(launcher: "origin", name: "Origin", classification: .localWrite, now: 0)
    #expect(!denials.denies(launchers: [origin], classification: .readOnly, now: 1))
    let denial = try #require(denials.matching(launchers: [origin], classification: .mutating, now: 1))
    #expect(denial.message(for: .aws).contains("two-minute denial is active for Origin"))
    #expect(denial.message(for: .aws).contains("AWS CLI → Execution Control"))
    #expect(denials.denies(launchers: [origin], classification: .mutating, now: 1))
    #expect(denials.denies(launchers: [origin], classification: .unknown, now: 119))
    #expect(!denials.denies(launchers: [], classification: .mutating, now: 1))
    #expect(!denials.denies(launchers: [origin], classification: .mutating, now: 120))
}

@Test func launcherWideDetachedChoiceOverridesLegacyGateAndExpiresProvenance() throws {
    let process = try ProcessExecution.capture(getpid())
    let origin = VerifiedLauncher(execution: process, identifier: "app", requirement: "app", runtime: .hardened, name: "App")
    var detached = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(), ancestors: [], launchers: [], arguments: ["pr", "list"], workingDirectory: "/")
    let legacy = GateConfiguration(launchers: ["app": LauncherRule(access: .readOnly, runtime: .hardened, allowDetachedProcesses: true)])
    var choice = LauncherPreferences(name: "App", path: "/Applications/App.app")
    choice.detached = false
    detached.settings.launchers["app"] = choice
    func request(_ evidence: ExecutionEvidence) throws -> CredentialRequest {
        try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    }
    #expect(try legacy.decision(for: request(detached), launchers: [origin]) == .approvalRequired)
    detached.settings.launchers["app"]?.detached = true
    #expect(try GateConfiguration().decision(for: request(detached), launchers: [origin]) == .allow)
    #expect(try GateConfiguration().decision(for: request(detached), launchers: []) == .approvalRequired)
    var provenance = RetainedProvenance()
    provenance.remember(detached, launchers: [origin], isLive: { _ in true })
    detached.settings.revision = UUID()
    #expect(provenance.resolve(detached, isLive: { _ in true }).isEmpty)
}

@Test func ordinaryGateEditsCannotSetDetachedPreference() throws {
    let policy = GateConfiguration()
    let edit = GateEdit(revision: policy.revision, launcher: "app", rule: LauncherRule(access: .readOnly, runtime: .hardened, allowDetachedProcesses: true))
    #expect(try edit.applying(to: policy).launchers["app"]?.allowDetachedProcesses == false)
}

@Test func removingLastToolReferenceDropsLauncherPreferences() throws {
    var settings = LauncherSettings()
    var prefs = LauncherPreferences(name: "Editor", path: "/Applications/Editor.app")
    prefs.listedTools = ["aws", "gh"]
    prefs.detached = true
    settings.launchers["editor"] = prefs
    settings.removeReference("editor", from: "gh", hasOtherRule: false)
    #expect(settings.launchers["editor"]?.listedTools == ["aws"])
    settings.removeReference("editor", from: "aws", hasOtherRule: true)
    #expect(settings.launchers["editor"]?.detached == true)
    settings.removeReference("editor", from: "gpg", hasOtherRule: false)
    #expect(settings.launchers.isEmpty)

    let rule = LauncherRule(access: nil, runtime: .hardened)
    let policy = GateConfiguration(launchers: ["editor": rule])
    var edit = GateEdit(revision: policy.revision, launcher: "editor", rule: rule)
    edit.remove = true
    #expect(try edit.applying(to: policy).launchers.isEmpty)
    #expect(throws: (any Error).self) { try edit.applying(to: policy, requiredLauncher: "editor") }
}

@Test func gateEditsSaveTogetherAgainstOneRevision() throws {
    let policy = GateConfiguration()
    let rule = LauncherRule(access: .readOnly, runtime: .hardened)
    let defaults = GateEdit(revision: policy.revision, launcher: nil, rule: rule)
    let launcher = GateEdit(revision: policy.revision, launcher: "agent", rule: rule)
    let updated = try [defaults, launcher].applying(to: policy)
    #expect(updated.defaultAccess == .readOnly)
    #expect(updated.launchers["agent"] == rule)
    #expect(throws: (any Error).self) { try [defaults, launcher].applying(to: updated) }
    #expect(throws: (any Error).self) { try [launcher, launcher].applying(to: policy) }
}
