import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func inheritedDefaultsAndAncestorDenialsArePreserved() throws {
    let process = try ProcessExecution.capture(getpid())
    let child = VerifiedLauncher(execution: process, identifier: "child", requirement: "child", runtime: .hardened, name: "Child")
    let ancestor = VerifiedLauncher(execution: process, identifier: "ancestor", requirement: "ancestor", runtime: .hardened, name: "Ancestor")
    let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data([1]), ancestors: [], launchers: [child, ancestor], arguments: ["pr", "create"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: UUID(), evidence: evidence)
    var config = GateConfiguration(defaultAccess: .fullExceptSecretDumps)
    #expect(config.decision(for: request) == .allow)
    config.launchers["child"] = LauncherRule(access: nil, runtime: .hardened)
    #expect(config.decision(for: request) == .allow)
    config.defaultAccess = .readOnly
    #expect(config.decision(for: request) == .approvalRequired)
    config.launchers["child"] = LauncherRule(access: .fullExceptSecretDumps, runtime: .hardened)
    config.launchers["ancestor"] = LauncherRule(access: nil, denial: .fullExceptSecretDumps, runtime: .hardened)
    #expect(config.decision(for: request) == .deny)
}

@Test func legacyUncheckedRulesCannotBeIntroduced() {
    let config = GateConfiguration(launchers: ["test": LauncherRule(access: nil, runtime: .legacyUnchecked)])
    #expect(throws: (any Error).self) { try config.validate() }
}
