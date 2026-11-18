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
    #expect(denials.denies(launchers: [origin], classification: .mutating, now: 1))
    #expect(denials.denies(launchers: [origin], classification: .unknown, now: 1))
    #expect(!denials.denies(launchers: [], classification: .mutating, now: 1))
    #expect(!denials.denies(launchers: [origin], classification: .mutating, now: 120))
}
