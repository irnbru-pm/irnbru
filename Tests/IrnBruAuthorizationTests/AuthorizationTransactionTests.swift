import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func staleCredentialCannotSavePolicyOrReleaseSecret() throws {
    let execution = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["pr", "create"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_GITHUB_COM", credentialRevision: UUID(), evidence: evidence)
    let policy = UUID()
    var persisted = false
    var released = false
    #expect(throws: (any Error).self) {
        try AuthorizationTransaction.fulfill(request: request, cancellation: RequestCancellation(), expectedPolicyRevision: policy,
            currentPolicyRevision: { policy }, currentCredentialRevision: { UUID() }, validateExecution: {},
            persistReviewedPolicy: { persisted = true }, perform: { released = true })
    }
    #expect(!persisted && !released)
}

@Test func disconnectedRequesterCannotFulfill() throws {
    let cancellation = RequestCancellation()
    cancellation.cancel()
    #expect(throws: (any Error).self) { try cancellation.validate() }
}

@Test func disconnectOnEitherSideOfCommitBoundary() throws {
    let evidence = ExecutionEvidence(kind: .github, target: try ProcessExecution.capture(getpid()), targetCodeHash: Data(),
        ancestors: [], launchers: [], arguments: ["pr", "create"], workingDirectory: "/")
    let request = try CredentialRequest(operation: .use, key: "GH_TOKEN_TEST", credentialRevision: nil, evidence: evidence)
    let revision = UUID()
    for beforeCommit in [true, false] {
        let connection = RequestCancellation()
        var saved = false, performed = false
        let result = Result {
            try AuthorizationTransaction.fulfill(request: request, cancellation: connection, expectedPolicyRevision: revision,
                currentPolicyRevision: { revision }, currentCredentialRevision: { nil },
                validateExecution: { if beforeCommit { connection.cancel() } },
                persistReviewedPolicy: { saved = true; connection.cancel() },
                perform: { performed = true })
        }
        if beforeCommit { #expect(throws: RequesterDisconnected.self) { try result.get() } }
        else { try result.get() }
        #expect(saved == !beforeCommit && performed == !beforeCommit)
    }
}
