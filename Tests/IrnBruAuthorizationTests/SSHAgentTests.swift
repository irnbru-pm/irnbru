import CProcessInfo
import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func sshCatalogRejectsDuplicateKeysAndInvalidNames() throws {
    let key = SSHAgentCredential(name: "Work", publicKey: "ssh-ed25519 YWJj")
    let valid = SSHAgentConfiguration(enabled: true, credentials: [key])
    #expect(valid.isValid)
    #expect(try JSONDecoder().decode(SSHAgentConfiguration.self, from: JSONEncoder().encode(valid)) == valid)
    #expect(!SSHAgentConfiguration(enabled: true, credentials: [key, SSHAgentCredential(name: "Other", publicKey: key.publicKey)]).isValid)
    #expect(!SSHAgentConfiguration(enabled: true, credentials: [SSHAgentCredential(name: "Bad\nName", publicKey: key.publicKey)]).isValid)
    #expect(SSHAgentConfiguration(enabled: false, credentials: [key]).credential(publicKeyDigest: key.publicKeyDigest!) == nil)
    #expect(valid.credential(publicKeyDigest: "wrong") == nil)
    #expect(valid.credential(publicKeyDigest: key.publicKeyDigest!) == key)
}

@Test func sshPoliciesRequireFullAuthenticationAuthorityAndLiveAncestry() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    let evidence = ExecutionEvidence(kind: .sshClient, target: process, targetCodeHash: Data(), ancestors: [], launchers: [launcher], arguments: ["ssh"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "BRU_SSH_CREDENTIAL_" + UUID().uuidString, credentialRevision: UUID(), evidence: evidence, tool: .ssh, sshContext: "fixture")
    #expect(request.classification == .mutating)
    #expect(GateConfiguration(defaultAccess: .noAccess).decision(for: request) == .approvalRequired)
    #expect(GateConfiguration(defaultAccess: .readOnly).decision(for: request) == .approvalRequired)
    #expect(GateConfiguration(defaultAccess: .fullExceptSecretDumps).decision(for: request) == .approvalRequired)
    #expect(GateConfiguration(defaultAccess: .fullIncludingSecretDumps).decision(for: request) == .allow)
    #expect(GateConfiguration(defaultAccess: .fullExceptSecretDumps, defaultDenial: .noAccess).decision(for: request) == .deny)
    for level in [SecretGateProtection.readOnlyAndUpdates, .readOnlyAndLocalWrites, .unknownOnly] {
        #expect(throws: (any Error).self) { try GateConfiguration(defaultAccess: level).validateSSH() }
    }
    let detached = GateConfiguration(defaultAccess: .noAccess, launchers: ["test": LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened, allowDetachedProcesses: true)])
    #expect(throws: (any Error).self) { try detached.validateSSH() }
    #expect(throws: (any Error).self) { try CredentialRequest(operation: .save, key: request.key, credentialRevision: nil, evidence: evidence, proposedValue: "private", tool: .ssh, sshContext: "fixture") }
}

@Test func sshGateOnlyUsesForkRuleWhenForkIsTheEffectiveLauncher() throws {
    func process(_ pid: Int32) -> ProcessExecution {
        var raw = AVProcessIdentity()
        raw.pid = pid
        return ProcessExecution(raw)
    }
    func launcher(_ name: String, _ pid: Int32) -> VerifiedLauncher {
        VerifiedLauncher(execution: process(pid), identifier: name, requirement: name, runtime: .hardened, name: name)
    }
    let git = launcher("git", 2), fork = launcher("Fork", 1)
    func evidence(_ parents: [VerifiedLauncher]) -> ExecutionEvidence {
        ExecutionEvidence(kind: .sshClient, target: process(3), targetCodeHash: Data(), ancestors: parents.map(\.execution),
                          launchers: parents, arguments: [], workingDirectory: "/")
    }
    let chain = evidence([git, fork])
    #expect(chain.configurableParents.map(\.requirement) == ["git", "Fork"])
    let policy = GateConfiguration(defaultAccess: .noAccess)
    let allow = LauncherRule(access: .fullIncludingSecretDumps, runtime: .hardened)
    let edit = GateEdit(revision: policy.revision, launcher: "Fork", rule: allow)
    let updated = try edit.applying(to: policy, for: chain)
    #expect(updated.launchers == ["Fork": allow])
    func decision(_ evidence: ExecutionEvidence) throws -> GateDecision {
        let request = try CredentialRequest(operation: .use, key: "BRU_SSH_CREDENTIAL_" + UUID().uuidString,
                                            credentialRevision: UUID(), evidence: evidence, tool: .ssh, sshContext: "fixture")
        return updated.decision(for: request)
    }
    #expect(try decision(chain) == .approvalRequired)
    #expect(try decision(evidence([fork])) == .allow)
    #expect(try decision(evidence([git])) == .approvalRequired)
    for ineligible in [nil, "ssh", "Other"] as [String?] {
        let edit = GateEdit(revision: policy.revision, launcher: ineligible, rule: allow)
        #expect(throws: AuthorizationFailure.self) { try edit.applying(to: policy, for: chain) }
    }
}
