import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

struct GitHubAuthFlowTests {
    private let a = GitHubAuthFlow.Account(host: "github.com", user: "fixture")
    private let b = GitHubAuthFlow.Account(host: "github.com", user: "other")
    private func flow(_ args: [String], users: [String] = ["fixture"], firstSave: String? = nil) throws -> GitHubAuthFlow? {
        let evidence = ExecutionEvidence(kind: .github, target: try ProcessExecution.capture(getpid()),
            targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: firstSave == nil ? .use : .save,
            key: firstSave ?? a.token, credentialRevision: nil, evidence: evidence,
            proposedValue: firstSave == nil ? nil : "fixture")
        let labels = try GitHubAccount.labels("github.com:\n  users:\n" + users.map { "    " + $0 + ":\n" }.joined())
        guard let plan = GitHubAuthFlow.Plan(request, labels: labels) else { return nil }
        return GitHubAuthFlow(id: request.id, plan: plan, evidence: evidence, task: .absent,
                              machine: nil, policies: [:], revisions: [:])
    }

    @Test func rejectUnrelatedCommandsAndAmbiguousAccounts() throws {
        for args in [["auth", "token"], ["auth", "status"], ["api", "auth", "login"],
                     ["auth", "refresh", "--unknown"], ["auth", "refresh", "-h", "elsewhere"],
                     ["auth", "switch"], ["auth", "logout", "-u", "absent"]] {
            #expect(try flow(args, users: ["fixture", "other", "third"]) == nil)
        }
        #expect(try flow(["auth", "login"], users: [], firstSave: "GH_TOKEN_UNRELATED") == nil)
        #expect(try flow(["auth", "switch", "-u", "a-b"], users: ["fixture", "a-b", "a_b"]) == nil)
    }

    @Test func refreshBindsAccountOrderAndTokenBytes() throws {
        var f = try #require(try flow(["auth", "refresh", "-s", "repo", "-r", "gist"]))
        #expect(f.plan.explanation.contains("request repo, remove gist"))
        #expect(f.next(.delete, key: a.alias, proposed: nil) == nil)
        #expect(f.next(.save, key: b.token, proposed: "x") == nil)
        #expect(f.next(.save, key: a.renewable, proposed: "x") == .removeAlternate(a.token))
        f.phase = .removeAlternate(a.token)
        #expect(f.next(.delete, key: a.renewable, proposed: nil) == nil)
        #expect(f.next(.delete, key: a.token, proposed: nil) == .clearDefault)
        f.phase = .activate
        #expect(f.next(.use, key: b.token, proposed: nil) == nil)
        f.advance(to: .complete, key: a.token, value: "new", revision: UUID())
        #expect(f.next(.save, key: a.alias, proposed: "changed") == nil)
        #expect(f.next(.save, key: a.alias, proposed: "new") == .complete)
    }

    @Test func logoutLimitsFallbackToOneKnownSuccessor() throws {
        let two = try #require(try flow(["auth", "logout"], users: ["fixture", "other"]))
        #expect(two.plan.successor == b)
        #expect(two.plan.explanation.contains("@other"))
        let three = try #require(try flow(["auth", "logout"], users: ["fixture", "other", "third"]))
        #expect(three.plan.successor == nil)
        #expect(!three.plan.keys.contains(b.token))
    }

    @Test func localLogoutDoesNotReleaseAnotherToken() throws {
        let args = ["auth", "logout", "-u", "other"]
        let users = ["fixture", "other"]
        let normal = try #require(try flow(args, users: users))
        let local = try #require(try flow(args + ["--no-revoke"], users: users))
        #expect(normal.next(.use, key: b.token, proposed: nil) == .initial)
        #expect(local.next(.use, key: b.token, proposed: nil) == nil)
        #expect(local.next(.delete, key: b.renewable, proposed: nil) == .removeToken)
    }
}
