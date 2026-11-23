import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func gpgLauncherAssignmentsSurviveMigrationAndRoundTrip() throws {
    let legacy = Data(#"{"generation":"91498AF3-D0E0-4961-8BFA-3479AA77A293","alternateLaunchers":["agent"],"publicKeys":{}}"#.utf8)
    var config = try JSONDecoder().decode(GPGConfiguration.self, from: legacy)
    #expect(config.keyCount == 2)
    config.keyCount = 12
    try config.rename(slot: 12, to: " Work ")
    config.launcherSlots["editor"] = 12
    config.launcherSlots["terminal"] = 1
    config = try JSONDecoder().decode(GPGConfiguration.self, from: JSONEncoder().encode(config))
    #expect(config.displayName(for: 12) == "Work")
    #expect(config.displayName(for: 1) == "Key 1 (default)")
    #expect(throws: (any Error).self) { try config.rename(slot: 13, to: "Unknown") }
    #expect(config.slot(for: []) == 1)
    #expect(config.slot(for: ["agent suffix"]) == 1)
    #expect(config.slot(for: ["other", "agent"]) == 2)
    #expect(config.slot(for: ["editor", "agent"]) == 12)
    #expect(config.slot(for: ["terminal", "editor"]) == 1)
    #expect(config.publicKeys.isEmpty)
    for slot in 1...12 {
        let name = "BRU_GPG_PRIVATE_KEY_\(slot)"
        #expect(GPGConfiguration.account(slot) == name)
        #expect(GPGConfiguration.slot(forAccount: name) == slot)
    }
    #expect(GPGConfiguration.slot(forAccount: "BRU_GPG_PRIVATE_KEY_02") == nil)
    #expect(GPGConfiguration.slot(forAccount: "BRU_GPG_PRIVATE_KEY_0") == nil)
}

@Test func gpgGateIsSigningOnlyAndDenialWins() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test", runtime: .hardened, name: "Test")
    let evidence = ExecutionEvidence(kind: .gpg, target: process, targetCodeHash: Data(), ancestors: [], launchers: [launcher], arguments: ["--status-fd=2", "-bsau", "ignored"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: GPGConfiguration.account(12), credentialRevision: UUID(), evidence: evidence, tool: .gpg, sshContext: "payload-sha256=fixture")
    let revision = UUID()
    let selected = try request.selectingGPGKey(slot: 2, revision: revision)
    #expect(selected.id == request.id && selected.context == request.context && selected.evidence == request.evidence)
    #expect(selected.key == GPGConfiguration.account(2) && selected.credentialRevision == revision)
    #expect(request.key == GPGConfiguration.account(12))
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
