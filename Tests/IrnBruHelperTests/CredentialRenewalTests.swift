import Foundation
import Testing
@testable import IrnBruAuthorization
@testable import IrnBruHelper

struct CredentialRenewalTests {
    @Test func explicitRefreshAndPersonalTokensStaySeparate() throws {
        func eligible(_ args: [String], service: String = "_refreshable:github.com") throws -> Bool {
            let evidence = ExecutionEvidence(kind: .github, target: try ProcessExecution.capture(getpid()),
                targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: args, workingDirectory: "/")
            let key = GitHubAccount.githubKey(service: service, account: "fixture")
            return try CredentialRenewal.eligible(CredentialRequest(operation: .use, key: key,
                credentialRevision: UUID(), evidence: evidence, proposedValue: nil))
        }
        #expect(try eligible(["pr", "list"]))
        #expect(try !eligible(["pr", "list"], service: "github.com"))
        #expect(try !eligible(["auth", "refresh"]))
        #expect(try !eligible(["--repo", "a/b", "auth", "refresh", "--scopes", "repo"]))
        #expect(try !eligible(["auth", "login"]))
    }

    @Test func stableMetadataAndAccountBoundaries() {
        func permits(_ tool: CredentialTool, _ original: String, _ replacement: String) -> Bool {
            CredentialRenewal.permits(tool, from: Data(original.utf8), to: Data(replacement.utf8))
        }
        let cases: [(CredentialTool, String, String)] = [
            (.railway, #"{"accessToken":"old","refreshToken":"r","tokenExpiresAt":2,"id":"stable"}"#, "stable"),
            (.gh, #"{"access_token":"old","refresh_token":"r","scope":"read"}"#, "read"),
            (.cf, #"{"oauth_token":"old","refresh_token":"r","scopes":["read"]}"#, "read"),
            (.vercel, #"{"token":"old","refreshToken":"r","team":"stable"}"#, "stable"),
            (.hog, #"{"accessToken":"old","refreshToken":"r","project":"stable"}"#, "stable"),
            (.gcloud, #"{"type":"authorized_user","refresh_token":"old","client_id":"stable"}"#, "stable"),
            (.doctl, #"{"access_token":"old","oauth":{"RefreshToken":"r","Scope":"read"}}"#, "read"),
            (.firebase, #"{"tokens":{"access_token":"old","refresh_token":"r"},"user":{"email":"stable"}}"#, "stable"),
            (.az, #"{"AccessToken":{"slot":{"home_account_id":"stable","secret":"old"}}}"#, "stable"),
        ]
        for (tool, old, field) in cases {
            let new = old.replacingOccurrences(of: "old", with: "rotated")
            #expect(permits(tool, old, new))
            #expect(!permits(tool, old, new.replacingOccurrences(of: field, with: "other")))
            #expect(!permits(tool, "", new))
            #expect(!permits(tool, old, "{}"))
        }
        #expect(!permits(.vercel, #"{"token":"old"}"#, #"{"token":"new"}"#))
        #expect(!permits(.hog, #"{"apiKey":"old"}"#, #"{"apiKey":"new"}"#))
    }

    @Test func sharedCachesCannotChangeMultipleAccounts() {
        let firebase = #"{"user":{"email":"a"},"tokens":{"access_token":"old","refresh_token":"r"},"additionalAccounts":[{"user":{"email":"b"},"tokens":{"access_token":"other","refresh_token":"s"}}]}"#
        let azure = #"{"AccessToken":{"a":{"home_account_id":"a","secret":"old"},"b":{"home_account_id":"b","secret":"other"}}}"#
        for (tool, original) in [(CredentialTool.firebase, firebase), (.az, azure)] {
            let one = original.replacingOccurrences(of: "old", with: "rotated")
            let two = one.replacingOccurrences(of: "other", with: "changed")
            #expect(CredentialRenewal.permits(tool, from: Data(original.utf8), to: Data(one.utf8)))
            #expect(!CredentialRenewal.permits(tool, from: Data(original.utf8), to: Data(two.utf8)))
        }
    }
}
