import CryptoKit
import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

@MainActor struct ProcessDecisionTests {
    private func scope(client: ProcessExecution, args: [String] = ["pr", "create"],
                       key: String = "GH_TOKEN_TEST", revision: UUID? = nil,
                       policy: UUID, operation: CredentialOperation = .use,
                       session: Data? = nil, project: String? = nil,
                       captured: ExecutionEvidence? = nil) throws -> ProcessDecisions.Scope? {
        let evidence = captured ?? ExecutionEvidence(kind: .github, target: client, targetCodeHash: Data([1]),
            ancestors: [], launchers: [], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: operation, key: key, credentialRevision: revision,
            evidence: evidence, proposedValue: operation == .save ? "synthetic" : nil)
        let script = BlessingService.Context(decision: { _, _ in .ordinaryPolicy }, scoped: false,
            processes: [], revisions: [], validatePending: {}, controllers: [], seals: RequestSeals(), validateControllers: { _ in })
        let pending = ToolApprovals.Pending(gate: "fixture", gitSSHNotice: nil, launchers: evidence.launchers, task: .absent,
            denialOffered: false, request: request, cancellation: RequestCancellation(), machineRevision: nil,
            policyRevision: policy, performOAuth: nil, script: script, validateContext: {}, finish: { _, _ in })
        return ProcessDecisions.scope(pending, aws: nil, destinations: [project], service: nil,
                                      redactsRedirects: false, session: session)
    }

    @Test func renewalConsumesOnlyTheOriginalLiveRelease() throws {
        let client = try ProcessExecution.capture(getpid())
        let revision = UUID(), policy = UUID()
        let read = try #require(try scope(client: client, revision: revision, policy: policy)?.read)
        let change = try #require(try scope(client: client, revision: revision, policy: policy, operation: .save)?.change)
        let now = ContinuousClock.now
        let original = SHA256.hash(data: Data("fixture".utf8))
        var decisions = ProcessDecisions()
        #expect(decisions.takeRenewal(change) == nil)
        decisions.released(read, original: original)
        #expect(decisions.takeRenewal(change) != nil)
        #expect(decisions.takeRenewal(change) == nil)
        for (r, p) in [(UUID(), policy), (revision, UUID())] {
            decisions.released(read, original: original)
            let other = try #require(try scope(client: client, revision: r, policy: p, operation: .save)?.change)
            #expect(decisions.takeRenewal(other) == nil)
            #expect(decisions.takeRenewal(change) == nil)
        }
        decisions.released(read, original: original, now: now)
        #expect(decisions.takeRenewal(change, now: now + .seconds(300)) == nil)
        decisions.released(read, original: original)
        decisions.invalidate(read.gate)
        #expect(decisions.takeRenewal(change) == nil)
        decisions.released(read, original: original)
        decisions.endRenewals()
        #expect(decisions.takeRenewal(change) == nil)
        decisions.released(read, original: original)
        decisions.deny(client)
        #expect(decisions.takeRenewal(change) == nil)
    }

    @Test func approvingTrustCarriesOnlyTheReviewedReadAcrossEnrollment() throws {
        let client = try ProcessExecution.capture(getpid())
        let parent = try ProcessExecution.capture(getppid())
        let owner = VerifiedLauncher(execution: parent, identifier: "rex", requirement: "rex",
                                     runtime: .hardened, name: "rex")
        let route = LauncherIntermediary(path: "/bin/zsh", identity: .signed(requirement: "zsh",
            identifier: "com.apple.zsh", runtime: .hardened), launcher: owner)
        let initial = LauncherSettings()
        let saved = route.adding(to: initial)
        let policy = UUID(), revision = UUID()
        func read(_ target: ProcessExecution, settings: LauncherSettings, trusted: Bool) throws -> ProcessDecisions.Read {
            var evidence = ExecutionEvidence(kind: .github, target: target, targetCodeHash: Data([1]),
                ancestors: [parent], launchers: trusted ? [owner] : [], arguments: ["auth", "refresh"], workingDirectory: "/")
            evidence.settings = settings
            evidence.intermediary = route
            if !trusted {
                evidence.inheritanceBlock = .unapproved("Review zsh")
                evidence.launcherBehindIntermediary = owner
            }
            return try #require(try scope(client: target, revision: revision, policy: policy, captured: evidence)?.read)
        }
        let reviewed = try read(client, settings: initial, trusted: false)
        let next = try read(client, settings: saved, trusted: true)
        var decisions = ProcessDecisions()
        decisions.approve(reviewed)
        #expect(!decisions.allows(next))
        #expect(reviewed.afterTrust(initial) == nil)
        decisions = ProcessDecisions()
        decisions.approve(try #require(reviewed.afterTrust(saved)))
        #expect(decisions.allows(next))
        #expect(!decisions.allows(reviewed))
        #expect(!decisions.allows(try read(parent, settings: saved, trusted: true)))
        #expect(!decisions.allows(try read(client, settings: route.adding(to: initial), trusted: true)))
        decisions.invalidate("fixture")
        #expect(!decisions.allows(next))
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
