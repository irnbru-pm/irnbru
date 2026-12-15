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
                 ["api", "graphql", "-F", "query=@body"], ["api", "repos/o/r/issues", "-XPOST", "-XGET"], ["api", "future/unreviewed"],
                 ["api", "graphql", "-f", "query=mutation { createUnknown(input:{}) { id } }"]] {
        #expect(ghRequestClassification(args) == .unknown)
    }
    #expect(ghRequestClassification(["api", "repos/o/r/actions/runners/registration-token", "-XPOST"]) == .secretDump)
    #expect(ghRequestClassification(["api", "repos/o/r/issues", "-f", "title=demo"]) == .mutating)
    #expect(ghRequestClassification(["api", "repos/o/r/issues", "-XGET"]) == .readOnly)
    #expect(ghRequestClassification(["api", "repos/o/r/immutable-releases", "-XGET"]) == .readOnly)
    #expect(ghRequestClassification(["api", "repos/o/r/immutable-releases", "-XPUT"]) == .unknown)
    #expect(ghRequestClassification(["api", "graphql", "-f", "query=mutation { deleteIssue(input:{id:\"x\"}) { clientMutationId } }"]) == .mutating)
}

@Test func enablingPrivateVulnerabilityReportingRequiresWriteAccess() {
    let endpoint = "repos/atomic-vault/atomic-vault/private-vulnerability-reporting"
    #expect(ghRequestClassification(["api", "--method", "PUT", endpoint, "--include"]) == .mutating)
    #expect(ghRequestClassification(["api", "-XDELETE", endpoint]) == .unknown)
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
        ["api", "-XPOST", releases + "?page=1"],
        ["api", "repos/acme/project/unreviewed?page=1"],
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
        ["api", "--cache", "--verbose", repo], ["api", "--cache=1h", "future/route"],
        ["api", "--header=Authorization: other", repo], ["api", "--hostname=other.example", repo],
        ["--hostname", "other.example", "api", repo],
    ] {
        #expect(ghRequestClassification(args) == .unknown)
    }
}

@Test func githubRESTReleaseTagAllowsAtSignOnlyInReviewedReads() {
    let endpoint = "repos/cloudflare/cf/releases/tags/cf@1.0.0-rc.7"
    #expect(ghRequestClassification(["api", endpoint]) == .readOnly)
    #expect(ghRequestClassification(["api", "-XHEAD", "/" + endpoint]) == .readOnly)
    #expect(ghRequestClassification(["api", "--cache=60s", endpoint]) == .localWrite)
    for args in [
        ["api", "-XPOST", endpoint],
        ["api", endpoint, "-f", "name=demo"],
        ["api", "repos/cloudflare@other/cf/releases/tags/v1"],
        ["api", "repos/cloudflare/cf/commits/cf@1.0.0"],
        ["api", "repos/cloudflare/cf/releases/tags/cf%401.0.0"],
        ["api", "//" + endpoint],
    ] {
        #expect(ghRequestClassification(args) == .unknown)
    }
}
