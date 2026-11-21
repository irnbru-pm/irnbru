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
    #expect(GateConfiguration(defaultAccess: .fullExceptSecretDumps).decision(for: request) == .allow)
    #expect(GateConfiguration(defaultAccess: .fullExceptSecretDumps, defaultDenial: .noAccess).decision(for: request) == .deny)
    for level in [SecretGateProtection.readOnly, .readOnlyAndLocalWrites, .fullIncludingSecretDumps] {
        #expect(throws: (any Error).self) { try GateConfiguration(defaultAccess: level).validateSSH() }
    }
    let detached = GateConfiguration(defaultAccess: .noAccess, launchers: ["test": LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened, allowDetachedProcesses: true)])
    #expect(throws: (any Error).self) { try detached.validateSSH() }
    #expect(throws: (any Error).self) { try CredentialRequest(operation: .save, key: request.key, credentialRevision: nil, evidence: evidence, proposedValue: "private", tool: .ssh, sshContext: "fixture") }
}
