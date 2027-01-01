import Foundation
import Testing
@testable import IrnBruAuthorization

@Test(arguments: [["credential-alias"], ["repo", "future-command"], ["AUTH", "token"], ["--", "auth", "token"], ["auth", "--show-token", "status"]])
func unknownCommandsNeverInheritAuthority(_ args: [String]) {
    #expect(ghRequestClassification(args) == .unknown)
    #expect(!SecretGateProtection.fullIncludingSecretDumps.allows(ghRequestClassification(args)))
}

@Test(arguments: [["auth", "token"], ["auth", "git-credential", "get"], ["auth", "status", "--show-token=true"]])
func disclosureNeverInheritsWriteAccess(_ args: [String]) {
    #expect(ghRequestClassification(args) == .secretDump)
    #expect(!SecretGateProtection.fullExceptSecretDumps.allows(ghRequestClassification(args)))
}

@Test func githubOperationsRetainTheirAccessLevels() {
    #expect(ghRequestClassification(["repo", "view"]) == .readOnly)
    #expect(ghRequestClassification(["pr", "checkout", "123"]) == .localWrite)
    #expect(ghRequestClassification(["repo", "delete", "owner/name"]) == .mutating)
    #expect(ghRequestClassification(["api", "graphql", "-f", "query=query { viewer { login } }"]) == .readOnly)
    #expect(ghRequestClassification(["api", "graphql", "-F", "query=@query.graphql"]) != .readOnly)
    #expect(ghRequestClassification(["api", "graphql", "-f", "query=mutation { deleteIssue(input:{id:\"x\"}) { clientMutationId } }"]) != .readOnly)
}

@Test func incompleteAndUnsupportedAPIRequestsRequireReview() {
    for args in [["api"], ["api", "--unknown", "repos/o/r"], ["api", "repos/o/r", "--input", "body"],
                 ["api", "repos/o/r/issues", "-X", "INVALID"], ["api", "graphql", "-f", "query=broken"],
                 ["api", "graphql", "-F", "query=@body"], ["api", "repos/o/r/issues", "-XPOST", "-XGET"],
                 ["api", "/graphql?query=other"]] {
        #expect(ghRequestClassification(args) == .unknown)
    }
    #expect(ghRequestClassification(["api", "repos/o/r/actions/runners/registration-token", "-XPOST"]) == .secretDump)
    #expect(ghRequestClassification(["api", "repos/o/r/issues", "-f", "title=demo"]) == .mutating)
    #expect(ghRequestClassification(["api", "repos/o/r/issues", "-XGET"]) == .readOnly)
    #expect(ghRequestClassification(["api", "repos/o/r/immutable-releases", "-XGET"]) == .readOnly)
    #expect(ghRequestClassification(["api", "repos/o/r/immutable-releases", "-XPUT"]) == .mutating)
    #expect(ghRequestClassification(["api", "graphql", "-f", "query=mutation { deleteIssue(input:{id:\"x\"}) { clientMutationId } }"]) == .mutating)
}

@Test func enablingPrivateVulnerabilityReportingRequiresWriteAccess() {
    let endpoint = "repos/atomic-vault/atomic-vault/private-vulnerability-reporting"
    #expect(ghRequestClassification(["api", "--method", "PUT", endpoint, "--include"]) == .mutating)
    #expect(ghRequestClassification(["api", "-XDELETE", endpoint]) == .mutating)
}

@Test func githubRESTReleaseReadsSupportStandardHeadersAndPagination() {
    let releases = "repos/acme/project/releases"
    for args in [
        ["api", "--paginate", releases + "?per_page=100&page=2"],
        ["api", "-H", "X-GitHub-Api-Version: 2026-03-10", releases + "/tags/v1.2.3"],
        ["api", "--header", "Accept: application/vnd.github+json", releases + "/latest"],
        ["api", "repos/acme/project/commits/main"],
    ] {
        #expect(ghRequestClassification(args) == .readOnly)
    }
    for args in [
        ["api", "-H", "Authorization: other", releases],
        ["api", "-H", "X-GitHub-Api-Version: 2026-03-10\r\nHost: other", releases],
        ["api", releases + "?page=1&access_token=other"],
        ["api", "https://other.example/path"],
    ] {
        #expect(ghRequestClassification(args) == .unknown)
    }
}

@Test func directAPICompatibilityPreservesCredentialBoundaries() {
    let repo = "repos/acme/project"
    let query = ["graphql", "-f", "query={ viewer { login } }"]
    #expect(ghAPIReviewExplanation(["api", "graphql", "-F", "query=@-"])?.contains("standard input") == true)
    #expect(ghAPIReviewExplanation(["api"] + query) == nil)
    for host in [["--hostname", "github.com"], ["--hostname=github.com"]] {
        #expect(ghRequestClassification(["api"] + query + host) == .readOnly)
    }
    #expect(ghRequestClassification(["api", "--method=GET", "-f", "per_page=1", "search/issues"]) == .readOnly)
    #expect(ghRequestClassification(["api", "-XPOST", repo + "/dispatches"]) == .mutating)
    #expect(ghRequestClassification(["api", "--header=Accept: application/vnd.github+json", repo]) == .readOnly)
    #expect(ghRequestClassification(["api", "-HX-GitHub-Api-Version: 2026-03-10", repo]) == .readOnly)
    #expect(ghRequestClassification(["api", "--cache", "1h30m", repo]) == .localWrite)
    #expect(ghRequestClassification(["api", "--cache=60s"] + query) == .localWrite)
    #expect(ghRequestClassification(["api", "--cache=60s", "-XPOST", repo + "/actions/runners/registration-token"]) == .secretDump)
    for args in [
        ["api", "--cache", "--verbose", repo],
        ["api", "--header=Authorization: other", repo], ["api", "--hostname=other.example", repo],
        ["--hostname", "other.example", "api", repo],
    ] {
        #expect(ghRequestClassification(args) == .unknown)
    }
}

@Test func githubDiffAndPatchHeadersPreserveAccessLevels() {
    let pull = ["api", "repos/o/r/pulls/42"]
    let diff = ["-H", "Accept: application/vnd.github.diff"]
    #expect(ghRequestClassification(pull + diff) == .readOnly)
    #expect(ghRequestClassification(pull + ["--header=accept:application/vnd.github.patch"]) == .readOnly)
    #expect(ghRequestClassification(pull + diff + ["--cache", "1h"]) == .localWrite)
    #expect(ghRequestClassification(pull + diff + ["-X", "PATCH"]) == .mutating)
    #expect(ghRequestClassification(["api", "repos/o/r/secret-scanning/alerts"] + diff) == .secretDump)
    for suffix in [".other", ".diff.extra", ".patch\r\nAuthorization: other"] {
        #expect(ghRequestClassification(pull + ["-H", "Accept: application/vnd.github" + suffix]) == .unknown)
    }
}

@Test func arbitraryRoutesFollowAutomicVaultMethodInference() {
    for endpoint in ["future/route", "/repos/o/r/future?page=1", "repos/cloudflare/cf/releases/tags/cf@1.0.0-rc.7",
                     "repos/cloudflare/cf/releases/tags/cf%401.0.0"] {
        #expect(ghRequestClassification(["api", endpoint]) == .readOnly)
        #expect(ghRequestClassification(["api", "-XHEAD", endpoint]) == .readOnly)
        #expect(ghRequestClassification(["api", "--cache=60s", endpoint]) == .localWrite)
        #expect(ghRequestClassification(["api", "-f", "name=demo", endpoint]) == .mutating)
        #expect(ghRequestClassification(["api", "-XGET", "-f", "name=demo", endpoint]) == .readOnly)
        for method in ["POST", "PUT", "PATCH", "DELETE"] {
            #expect(ghRequestClassification(["api", "--method", method, endpoint, "--include"]) == .mutating)
        }
    }
    let mutation = "query=mutation { addStar(input: {}) { clientMutationId } }"
    #expect(ghRequestClassification(["api", "graphql", "-f", mutation]) == .mutating)
}

@Test func githubRESTFiltersAndRefs() {
    let repo = "repos/{owner}/{repo}"
    #expect(ghRequestClassification(["api", repo + "/pulls?state=open&head=org:feature&per_page=50"]) == .readOnly)
    #expect(ghRequestClassification(["api", "search/issues?q=repo%3Aorg%2Fproject+is%3Aopen"]) == .readOnly)
    #expect(ghRequestClassification(["api", repo + "/branches/{branch}"]) == .readOnly)
    #expect(ghRequestClassification(["api", "-XPOST", repo + "/actions/runners/{branch}"]) == .unknown)
    #expect(ghRequestClassification(["api", repo + "/git/ref/heads/main"]) == .readOnly)
    #expect(ghRequestClassification(["api", "-XPATCH", repo + "/git/refs/heads/main"]) == .mutating)
    for path in ["/pulls?access_token=other", "/git/ref/heads/../main", "/pulls//1", "/%2e%2e/other"] {
        #expect(ghRequestClassification(["api", repo + path]) == .unknown)
    }
}

@Test func githubRESTSensitiveResponsesOverrideMethodDefaults() {
    for endpoint in ["app/installations/1/access_tokens", "app-manifests/code/conversions",
                     "orgs/acme/actions/runners/generate-jitconfig",
                     "/repositories/123/actions/runners/REGISTRATION%2Dtoken/?foo=1",
                     "applications/client/token/scoped", "repos/o/r/actions/runners/remove-token"] {
        #expect(ghRequestClassification(["api", "-XPOST", endpoint]) == .secretDump)
    }
    #expect(ghRequestClassification(["api", "repos/o/r/secret-scanning/alerts"]) == .secretDump)
    #expect(ghRequestClassification(["api", "repos/o/r/actions/artifacts/123/zip"]) == .unknown)
    #expect(ghRequestClassification(["api", "-XDELETE", "repos/o/r/actions/runs/123/logs"]) == .mutating)
    #expect(ghRequestClassification(["api", "-XDELETE", "applications/client/token"]) == .mutating)
}

@Test func actionsLogsRequireRedirectRedaction() {
    for suffix in ["jobs/123", "jobs/123/steps/1", "runs/123", "runs/123/attempts/2"] {
        let args = ["api", "repos/o/r/actions/" + suffix + "/logs"]
        for flags in [[], ["--allow-escape-sequences"], ["--include"]] {
            #expect(ghRequestClassification(args + flags) == .unknown)
            #expect(ghRequestClassification(args + flags, redactsRedirects: true) == .readOnly)
        }
        for flags in [["--verbose"], ["--cache=1h"]] {
            #expect(ghRequestClassification(args + flags, redactsRedirects: true) == .unknown)
        }
    }
    #expect(ghRequestClassification(["api", "repos/o/r/actions/artifacts/1/zip"], redactsRedirects: true) == .unknown)
    #expect(ghRequestClassification(["api", "repos/o/r/issues", "--allow-escape-sequences", "-f", "title=x"]) == .mutating)
}

@Test func deploymentEnvironmentUpdatesUseTheWriteGateAndShowTheirTarget() throws {
    let process = try ProcessExecution.capture(getpid())
    let launcher = VerifiedLauncher(execution: process, identifier: "test", requirement: "test",
                                    runtime: .hardened, name: "Test")
    func decision(_ args: [String], policy: GateConfiguration = GateConfiguration()) throws -> GateDecision {
        let evidence = ExecutionEvidence(kind: .github, target: process, targetCodeHash: Data(),
            ancestors: [], launchers: [launcher], arguments: args, workingDirectory: "/")
        let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: nil, evidence: evidence)
        return policy.decision(for: request)
    }
    let target = "repos/acme/widgets/environments/production"
    for args in [
        ["api", "--method", "PUT", target],
        ["api", target, "-XPUT", "-F", "wait_timer=5"],
        ["api", "--method=PUT", "-f", "prevent_self_review=true", target],
    ] {
        #expect(ghRequestClassification(args) == .mutating)
        #expect(redactedAuthorizationArguments(tool: "gh", arguments: args).contains(target))
        #expect(try decision(args) == .approvalRequired)
    }
    #expect(ghRequestClassification(["api", target]) == .readOnly)
    #expect(ghRequestClassification(["api", "-XPUT", "repos/acme/widgets/topics"]) == .mutating)
    for input in [["--input", "-"], ["-F", "reviewers=@reviewers.json"], ["--input=policy.json"]] {
        let args = ["api", "-XPUT", target] + input
        #expect(ghRequestClassification(args) == .unknown)
        #expect(try decision(args, policy: GateConfiguration(defaultAccess: .fullIncludingSecretDumps)) == .approvalRequired)
    }
}
