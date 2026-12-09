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
    #expect(config.displayName(for: 1) == "Key 1")
    #expect(throws: (any Error).self) { try config.rename(slot: 13, to: "Unknown") }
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
    let rule = LauncherRule(access: .readOnlyAndLocalWrites, runtime: .hardened)
    let legacy = GateConfiguration(defaultAccess: .noAccess, launchers: ["agent": rule, "default": rule])
    var settings = LauncherSettings()
    config.migrateAutomaticAssignments(into: &settings, policies: [1: legacy])
    #expect(settings.launchers.compactMapValues(\.automaticSigningSlot) == ["agent": 2, "default": 1])
}

@Test func gpgAutomaticSigningRequiresMatchingLauncherAndKey() {
    var settings = LauncherSettings()
    var prefs = LauncherPreferences(name: "Agent", path: "")
    prefs.automaticSigningSlot = 2
    settings.launchers["agent"] = prefs
    prefs.automaticSigningSlot = 3
    settings.launchers["editor"] = prefs
    func select(_ slot: Int?, _ ids: [String]) -> GPGSigningSelection {
        GPGSigningSelection(requestedSlot: slot, launcherIDs: ids, settings: settings)
    }
    #expect(select(nil, ["agent", "editor"]).slot == 2)
    #expect(select(2, ["agent"]).automaticSigner == "agent")
    #expect(select(3, ["agent", "editor"]).slot == 3)
    #expect(select(3, ["agent", "editor"]).automaticSigner == nil)
    #expect(select(nil, ["other"]).slot == 1)
    #expect(select(2, ["other"]).automaticSigner == nil)
    settings.launchers["agent"]?.automaticSigningSlot = 3
    #expect(select(nil, ["agent"]).slot == 3)
    settings.launchers["agent"]?.automaticSigningSlot = nil
    #expect(select(nil, ["agent"]).automaticSigner == nil)
}

@Test func gpgReviewsAssignedKeyAcrossBlockedIntermediary() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "chatgpt", requirement: "chatgpt",
                                    runtime: .hardened, name: "ChatGPT")
    var settings = LauncherSettings()
    var prefs = LauncherPreferences(name: launcher.name, path: "")
    prefs.automaticSigningSlot = 2
    settings.launchers[launcher.requirement] = prefs
    var evidence = ExecutionEvidence(kind: .gpg, target: process, targetCodeHash: Data(),
                                     ancestors: [process], launchers: [], arguments: [], workingDirectory: "/")
    evidence.settings = settings
    evidence.gpgReviewLauncher = launcher

    let selected = GPGSigningSelection(requestedSlot: nil, launchers: [], evidence: evidence, defaultSlot: 1)
    #expect(selected.slot == 2)
    #expect(selected.automaticSigner == nil)
    #expect(selected.requiresLauncherReview)
    let explicit = GPGSigningSelection(requestedSlot: 1, launchers: [], evidence: evidence, defaultSlot: 1)
    #expect(explicit.slot == 1)
    #expect(explicit.automaticSigner == nil)

    let intermediary = VerifiedLauncher(execution: try ProcessExecution.capture(getppid()), identifier: "python", requirement: "python",
                                        runtime: .protectedInstallation, name: "Python")
    evidence.gpgReviewLauncher = nil
    let throughPython = GPGSigningSelection(requestedSlot: nil, launchers: [intermediary, launcher], evidence: evidence, defaultSlot: 1)
    #expect(throughPython == selected)
    let direct = GPGSigningSelection(requestedSlot: nil, launchers: [launcher], evidence: evidence, defaultSlot: 1)
    #expect(direct.slot == 2)
    #expect(direct.automaticSigner == launcher.requirement)
    #expect(!direct.requiresLauncherReview)
}

@Test func gpgMigrationOnlyCarriesForwardExplicitAutomaticSigning() {
    var config = GPGConfiguration()
    config.keyCount = 2
    let allow = LauncherRule(access: .readOnlyAndLocalWrites, runtime: .hardened)
    let ask = LauncherRule(access: .noAccess, runtime: .hardened)
    let deny = LauncherRule(access: .readOnlyAndLocalWrites, denial: .noAccess, runtime: .hardened)
    let first = GateConfiguration(defaultAccess: .readOnlyAndLocalWrites, launchers: ["shared": ask, "blocked": deny])
    let second = GateConfiguration(defaultAccess: .noAccess, launchers: ["agent": allow, "shared": allow, "listed": allow])
    var settings = LauncherSettings()
    config.hasKeyPolicies = true
    var listed = LauncherPreferences(name: "Listed", path: "")
    listed.listedTools = ["gpg"]
    settings.launchers["listed"] = listed
    config.migrateAutomaticAssignments(into: &settings, policies: [1: first, 2: second])
    #expect(settings.launchers.compactMapValues(\.automaticSigningSlot) == ["agent": 2])
}

@Test func deletingSigningKeyPreservesOtherSlots() throws {
    var config = GPGConfiguration()
    config.keyCount = 3
    try config.rename(slot: 1, to: "Personal")
    try config.rename(slot: 2, to: "Agents")
    config.launcherSlots = ["terminal": 1, "agent": 2]
    try config.removeKey(1)
    let restored = try JSONDecoder().decode(GPGConfiguration.self, from: JSONEncoder().encode(config))
    #expect(restored.keySlots == [2, 3])
    #expect(restored.keyCount + 1 == 4)
    #expect(restored.pendingDeletion == 1)
    #expect(restored.keyNames == [2: "Agents"])
    #expect(restored.launcherSlots == ["agent": 2])
    #expect(!restored.containsKey(1))
    #expect(throws: AuthorizationFailure.self) { try config.rename(slot: 1, to: "Deleted") }
    let selection = GPGSigningSelection(requestedSlot: nil, launcherIDs: [], settings: LauncherSettings(),
                                        defaultSlot: try #require(restored.keySlots.first))
    #expect(selection.slot == 2)
    #expect(selection.automaticSigner == nil)
}
