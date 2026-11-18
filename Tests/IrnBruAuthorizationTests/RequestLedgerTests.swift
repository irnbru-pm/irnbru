import Foundation
import Testing
@testable import IrnBruAuthorization

private func request() throws -> CredentialRequest {
    let execution = try ProcessExecution.capture(getpid())
    let evidence = ExecutionEvidence(kind: .github, target: execution, targetCodeHash: Data([1]), ancestors: [], launchers: [], arguments: ["repo", "view"], workingDirectory: "/")
    return try CredentialRequest(operation: .use, key: "GH_TOKEN_GITHUB_COM", credentialRevision: UUID(), evidence: evidence)
}

@Test func decisionsAreConsumedOnceAndCancellationInvalidatesThem() throws {
    var ledger = RequestLedger()
    let first = try request()
    try ledger.insert(first)
    #expect(try ledger.take(first.id) == first)
    #expect(throws: (any Error).self) { try ledger.take(first.id) }
    let canceled = try request()
    try ledger.insert(canceled)
    ledger.cancel(canceled.id)
    #expect(throws: (any Error).self) { try ledger.take(canceled.id) }
}

@Test func expiredApprovalCannotBeTaken() throws {
    var ledger = RequestLedger()
    let value = try request()
    let start = ContinuousClock.now
    try ledger.insert(value, now: start)
    #expect(throws: (any Error).self) { try ledger.take(value.id, now: start.advanced(by: .seconds(301))) }
}

@Test func runtimeExceptionsCannotBroadenStoredAuthority() {
    #expect(!LauncherRuntimeRequirement.hardened.allows(.hardenedWithLibraryValidationDisabled))
    #expect(!LauncherRuntimeRequirement.hardenedAllowingLibraryValidationDisabled.allows(.unsafeEntitlements(["com.apple.security.get-task-allow"])))
}

@Test func processArgumentsAreTakenFromTheLiveExecution() throws {
    #expect(try processArguments(getpid()) == Array(CommandLine.arguments.dropFirst()))
    let current = try ProcessExecution.capture(getpid())
    try current.validate()
}
