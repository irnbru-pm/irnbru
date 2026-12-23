import Foundation
import Testing
@testable import IrnBruAuthorization

@Test(arguments: Paranoia.allCases)
func paranoiaDecisionsSurviveRelaunch(_ preset: Paranoia) throws {
    let encoded = try JSONEncoder().encode(KeychainDefaults(gatePreset: preset))
    let saved = try JSONDecoder().decode(KeychainDefaults.self, from: encoded)
    #expect(saved.gatePreset == preset)
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "agent", requirement: "agent", runtime: .hardened, name: "Agent")
    func evidence(_ args: [String], verified: Bool = true, kind: ManagedTarget = .github) -> ExecutionEvidence {
        ExecutionEvidence(kind: kind, target: process, targetCodeHash: Data([1]), ancestors: [],
                          launchers: verified ? [launcher] : [], arguments: args, workingDirectory: "/")
    }
    var gate = GateConfiguration(defaultAccess: saved.gatePreset.defaultAccess(for: .gh))
    func decision(_ args: [String], verified: Bool = true, operation: CredentialOperation = .use) throws -> GateDecision {
        let request = try CredentialRequest(operation: operation, key: "GH_TOKEN_TEST", credentialRevision: UUID(),
                                            evidence: evidence(args, verified: verified), proposedValue: operation == .save ? "new" : nil)
        return gate.decision(for: request)
    }
    for _ in 0..<2 {
        #expect(try decision(["repo", "view"]) == (preset == .paranoid ? .approvalRequired : .allow))
    }
    #expect(try decision(["repo", "delete", "owner/name"]) == (preset == .yolo ? .allow : .approvalRequired))
    #expect(try decision(["auth", "token"]) == .approvalRequired)
    #expect(try decision(["repo", "future-command"]) == .approvalRequired)
    #expect(try decision(["repo", "view"], verified: false) == .approvalRequired)
    #expect(try decision(["repo", "view"], operation: .save) == .approvalRequired)
    #expect(try decision(["repo", "view"], operation: .delete) == .approvalRequired)
    gate.defaultDenial = .noAccess
    #expect(try decision(["repo", "view"]) == .deny)
    for kind in [ManagedTarget.managementApp, .scriptRunner] {
        let install = ["install", "jq"]
        #expect(saved.gatePreset.allowsPackageChange(from: evidence(install, kind: kind)) == (preset == .yolo))
        #expect(!saved.gatePreset.allowsPackageChange(from: evidence(install, verified: false, kind: kind)))
        var blocked = evidence(install, kind: kind)
        blocked.launcherVerificationFailure = "Verification failed"
        #expect(!saved.gatePreset.allowsPackageChange(from: blocked))
    }
    for tool in [CredentialTool.keyring, .ssh, .gpg] {
        #expect(saved.gatePreset.defaultAccess(for: tool) == .noAccess)
    }
}
