import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

@MainActor struct ProcessDecisionTests {
    private func scope(client: ProcessExecution, args: [String] = ["pr", "create"],
                       key: String = "GH_TOKEN_TEST", revision: UUID? = nil,
                       policy: UUID, operation: CredentialOperation = .use,
                       session: Data? = nil, project: String? = nil) throws -> ProcessDecisions.Scope? {
        let evidence = ExecutionEvidence(kind: .github, target: client, targetCodeHash: Data([1]),
            ancestors: [], launchers: [], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: operation, key: key, credentialRevision: revision,
            evidence: evidence, proposedValue: operation == .save ? "synthetic" : nil)
        let script = BlessingService.Context(decision: { _, _ in .ordinaryPolicy }, scoped: false,
            processes: [], revisions: [], validatePending: {}, controllers: [], seals: RequestSeals(), validateControllers: { _ in })
        let pending = ToolApprovals.Pending(gate: "fixture", gitSSHNotice: nil, launchers: [], task: .absent,
            denialOffered: false, request: request, cancellation: RequestCancellation(), machineRevision: nil,
            policyRevision: policy, performOAuth: nil, script: script, validateContext: {}, finish: { _, _ in })
        return ProcessDecisions.scope(pending, aws: nil, destinations: [project], service: nil,
                                      redactsRedirects: false, session: session)
    }

    @Test func exactReadsExpireWithoutRenewal() throws {
        var decisions = ProcessDecisions()
        let client = try ProcessExecution.capture(getpid()), policy = UUID()
        let read = try #require(try scope(client: client, policy: policy)?.read)
        let now = ContinuousClock.now
        decisions.approve(read, now: now)
        #expect(decisions.allows(read, now: now + .seconds(299)))
        #expect(!decisions.allows(read, now: now + .seconds(300)))
        let changed = try [
            scope(client: client, args: ["pr", "merge"], policy: policy),
            scope(client: client, key: "GH_TOKEN_OTHER", policy: policy),
            scope(client: client, revision: UUID(), policy: policy),
            scope(client: client, policy: UUID()),
            scope(client: client, policy: policy, session: Data("replacement".utf8)),
            scope(client: client, policy: policy, project: "other")
        ]
        for candidate in changed {
            let different = try #require(candidate?.read)
            #expect(!decisions.allows(different, now: now))
        }
        decisions.invalidate("fixture")
        #expect(!decisions.allows(read, now: now))
    }

    @Test func denialOverridesPriorApprovalsButDoesNotFollowANewExecution() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        try process.run()
        defer { if process.isRunning { process.terminate() } }
        var decisions = ProcessDecisions()
        let client = try ProcessExecution.capture(process.processIdentifier), now = ContinuousClock.now
        let read = try #require(try scope(client: client, policy: UUID())?.read)
        decisions.approve(read, now: now)
        decisions.deny(client, now: now)
        #expect(!decisions.allows(read, now: now))
        #expect(decisions.denies(client, now: now + .seconds(299)))
        #expect(!decisions.denies(client, now: now + .seconds(300)))
        #expect(!decisions.denies(try ProcessExecution.capture(getpid()), now: now))
        process.terminate()
        process.waitUntilExit()
        decisions.prune(now: now)
        #expect(!decisions.denies(client, now: now))
    }

    @Test func mutationsAndGitCredentialProtocolDoNotInheritReadApproval() throws {
        let client = try ProcessExecution.capture(getpid()), policy = UUID()
        for operation in [CredentialOperation.save, .delete] {
            let mutation = try #require(try scope(client: client, policy: policy, operation: operation))
            #expect(mutation.read == nil)
        }
        let git = try scope(client: client, args: ["auth", "git-credential", "get"], policy: policy)
        #expect(git == nil)
    }
}
