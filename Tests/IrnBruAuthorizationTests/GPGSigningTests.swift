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

@Test func gpgChoosesFirstMatchingKeyBeforeEvaluatingAccess() throws {
    let first = GateConfiguration(defaultAccess: .noAccess)
    let later = GateConfiguration(defaultAccess: .readOnlyAndLocalWrites)
    let gates = [2: later, 1: first]
    let memberships: [Int: Set<String>] = [2: ["agent", "second"], 1: ["agent"]]
    #expect(gates[GPGConfiguration.firstMatchingSlot(requirements: ["agent"], memberships: memberships)] == first)
    #expect(GPGConfiguration.firstMatchingSlot(requirements: ["second"], memberships: memberships) == 2)
    #expect(GPGConfiguration.firstMatchingSlot(requirements: ["other"], memberships: memberships) == 1)
}

@Test func gitSigningFingerprintOverridesAutomaticSelection() throws {
    let fingerprint = String(repeating: "a1", count: 20)
    for args in [["--status-fd=2", "-bsau", fingerprint], ["-u" + fingerprint], ["-bsau" + fingerprint], ["--local-user=" + fingerprint],
                 ["--detach-sign", "--local-user", "0x" + fingerprint]] {
        #expect(try GPGConfiguration.requestedFingerprint(args) == fingerprint.uppercased())
    }
    #expect(try GPGConfiguration.requestedFingerprint(["-bsau", "A User <user@example.com>"]) == nil)
    #expect(try GPGConfiguration.requestedFingerprint(["--detach-sign"]) == nil)
    for args in [["-bsau"], ["-bsau", "bad"], ["-u", fingerprint, "--local-user", fingerprint]] {
        #expect(throws: (any Error).self) { try GPGConfiguration.requestedFingerprint(args) }
    }
}

@Test func gpgMigratesExistingRulesToAssignedKeys() {
    var config = GPGConfiguration()
    config.keyCount = 2
    config.launcherSlots = ["agent": 2, "unlisted": 2]
    let rule = LauncherRule(access: .noAccess, denial: .noAccess, runtime: .hardened)
    let legacy = GateConfiguration(defaultAccess: .noAccess, launchers: ["agent": rule, "default": rule])
    let first = config.migratedPolicy(for: 1, legacy: legacy, listed: ["agent"])
    let second = config.migratedPolicy(for: 2, legacy: legacy, listed: ["agent"])
    #expect(first.launchers == ["default": rule])
    #expect(second.launchers["agent"] == rule && second.launchers["unlisted"] != nil)
    #expect(first.defaultAccess == legacy.defaultAccess && second.defaultAccess == legacy.defaultAccess)
}
