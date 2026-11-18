import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func gpgAlternateSelectionIsExactAndDoesNotFallback() {
    var config = GPGConfiguration()
    config.alternateLaunchers = ["designated requirement A"]
    #expect(config.key(for: []) == "AV_GPG_PRIVATE_KEY")
    #expect(config.key(for: ["designated requirement A suffix"]) == "AV_GPG_PRIVATE_KEY")
    #expect(config.key(for: ["other", "designated requirement A"]) == "AV_GPG_AGENT_PRIVATE_KEY")
    // No alternate public key has been configured: selection still requires it.
    #expect(config.publicKeys.isEmpty)
}

@Test func gpgGateIsSigningOnlyAndDenialWins() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    let evidence = ExecutionEvidence(kind: .gpg, target: process, targetCodeHash: Data(), ancestors: [], launchers: [launcher], arguments: ["--status-fd=2", "-bsau", "ignored"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "AV_GPG_PRIVATE_KEY", credentialRevision: UUID(), evidence: evidence, tool: .gpg, sshContext: "payload-sha256=fixture")
    #expect(request.classification == .localWrite)
    #expect(GateConfiguration(defaultAccess: .noAccess).decision(for: request) == .approvalRequired)
    #expect(GateConfiguration(defaultAccess: .readOnlyAndLocalWrites).decision(for: request) == .allow)
    #expect(GateConfiguration(defaultAccess: .readOnlyAndLocalWrites, defaultDenial: .noAccess).decision(for: request) == .deny)
    #expect(throws: (any Error).self) { try GateConfiguration(defaultAccess: .fullExceptSecretDumps).validateGPG() }
    #expect(throws: (any Error).self) { try CredentialRequest(operation: .save, key: request.key, credentialRevision: nil, evidence: evidence, proposedValue: "private", tool: .gpg, sshContext: "fixture") }
    #expect(throws: (any Error).self) { try CredentialRequest(operation: .use, key: "GH_TOKEN_GITHUB_COM", credentialRevision: nil, evidence: evidence, tool: .gpg, sshContext: "fixture") }
    #expect(throws: (any Error).self) { try CredentialRequest(operation: .use, key: request.key, credentialRevision: nil, evidence: evidence, tool: .gpg) }
}

@Test func gpgGitAdapterRetainsSigningCommandForms() {
    #expect(isGPGSigningInvocation(["--status-fd=2", "-bsau", "key"]))
    #expect(isGPGSigningInvocation(["--detach-sign"]))
    #expect(isGPGSigningInvocation(["--sign"]))
    #expect(!isGPGSigningInvocation(["--verify", "signature"]))
    #expect(!isGPGSigningInvocation(["--list-secret-keys"]))
}
