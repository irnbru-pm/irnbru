import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

struct SessionAuthFlowTests {
    private typealias Action = SessionAuthFlow.Action

    @Test func bindsNamedTargets() {
        #expect(Action.parse(.doctl, ["auth", "init", "--context", "work"], profile: "work") == .signIn)
        #expect(Action.parse(.doctl, ["--context", "work", "auth", "remove"], profile: "work") == .signOut)
        #expect(Action.parse(.gcloud, ["auth", "login", "work", "--no-launch-browser"], profile: "work") == .signIn)
        #expect(Action.parse(.gcloud, ["auth", "revoke", "work"], profile: "work") == .revoke)
        #expect(Action.parse(.cf, ["auth", "create", "work"], profile: "work") == .signIn)
        #expect(Action.parse(.cf, ["auth", "delete", "work"], profile: "work") == .signOut)
        #expect(Action.parse(.supabase, ["login", "--profile", "work", "--no-browser"], profile: "work") == .signIn)
        #expect(Action.parse(.railway, ["login", "--browserless"], profile: "default") == .signIn)
        #expect(Action.parse(.vercel, ["logout"], profile: "work") == .signOut)
    }

    @Test func excludesUnrelatedAndAmbiguousInvocations() {
        let rejected: [(CredentialTool, [String])] = [
            (.doctl, ["auth", "token"]), (.doctl, ["auth", "remove"]),
            (.doctl, ["auth", "init", "--context", "other"]),
            (.doctl, ["auth", "login", "--context", "work", "--context", "work"]),
            (.gcloud, ["auth", "revoke", "--all"]), (.gcloud, ["auth", "revoke", "other"]),
            (.gcloud, ["auth", "application-default", "login"]), (.cf, ["auth", "delete", "other"]),
            (.cf, ["auth", "login", "--profile", "elsewhere"]), (.supabase, ["login", "--token", "secret"]),
            (.railway, ["run", "logout"]), (.vercel, ["deploy"]), (.firebase, ["login"]),
            (.az, ["logout"]), (.fly, ["auth", "login"]), (.hog, ["auth", "logout"])
        ]
        for (tool, args) in rejected { #expect(Action.parse(tool, args, profile: "work") == nil) }
    }

    @MainActor @Test func sameProcessAndRecordOnlyUntilDeadline() throws {
        let policy = UUID()
        func make(_ profile: String = "work", pid: pid_t = getpid(), revision: UUID? = nil,
                  value: String = "original") throws -> SessionAuthFlow {
            let evidence = ExecutionEvidence(kind: .supabase, target: try ProcessExecution.capture(pid),
                targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["login"], workingDirectory: "/")
            let context = CloudSessionContext(profile: profile)
            let request = try CredentialRequest(operation: .use, key: context.key(for: .supabase), credentialRevision: nil,
                evidence: evidence, tool: .supabase, cloudContext: context)
            let script = BlessingService.Context(decision: { _, _ in .ordinaryPolicy }, scoped: false,
                processes: [], revisions: [], validatePending: {}, controllers: [], seals: RequestSeals(), validateControllers: { _ in })
            let pending = ToolApprovals.Pending(gate: "fixture", gitSSHNotice: nil, launchers: [], task: .absent,
                denialOffered: false, request: request, cancellation: RequestCancellation(), machineRevision: nil,
                policyRevision: revision ?? policy, performOAuth: nil, script: script, validateContext: {}, finish: { _, _ in })
            return try #require(SessionAuthFlow(pending, session: Data(value.utf8)))
        }
        let now = ContinuousClock.now
        var flow = try make()
        let step = try make()
        #expect(!flow.accepts(step, operation: .save, now: now))
        flow.deadline = now + .seconds(300)
        #expect(flow.accepts(step, operation: .save, now: now))
        #expect(!flow.accepts(step, operation: .delete, now: now))
        #expect(!flow.accepts(step, operation: .save, now: now + .seconds(300)))
        for other in try [make("personal"), make(pid: getppid()), make(revision: UUID()), make(value: "changed")] {
            #expect(!flow.accepts(other, operation: .save, now: now))
        }
    }
}
