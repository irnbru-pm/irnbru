import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func temporaryGrantCannotCrossTaskOrDiscloseSecretsAndExpires() {
    let controller = TemporaryAccessGrantController()
    let task = AgentTaskContext(provider: .codex, id: UUID())
    let scope = TemporaryAccessGrantScope(authorizationGateID: "gh", launcherDesignatedRequirement: "test", launcherRuntimeRequirement: .hardened, agentTaskContext: task)
    let now = Date()
    _ = controller.start(scope: scope, launcherName: "Test", authorizationGateName: "GitHub", wallNow: now, monotonicNow: 100)
    func eligible(_ context: AgentTaskContext, _ classification: SecretGateRequestClassification, seconds: Double = 1) -> Bool {
        controller.withActiveLease(authorizationGateID: "gh", launcherDesignatedRequirement: "test", launcherRuntimeProtection: .hardened, agentTaskContext: context, classification: classification,
            wallNow: now.addingTimeInterval(seconds), monotonicNow: 100 + seconds) { _ in true } == true
    }
    #expect(eligible(task, .mutating))
    #expect(!eligible(task, .secretDump))
    #expect(!eligible(task, .unknown))
    #expect(!eligible(AgentTaskContext(provider: .codex, id: UUID()), .mutating))
    #expect(!eligible(task, .mutating, seconds: 601))
}
