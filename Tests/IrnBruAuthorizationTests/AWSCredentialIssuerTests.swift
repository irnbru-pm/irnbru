import Foundation
import Testing
@testable import IrnBruAuthorization

private let baseAWS = AWSCredentials(accessKeyID: "TEST_BASE", secretAccessKey: "synthetic")
private let temporaryAWS = AWSCredentials(accessKeyID: "TEST_TEMP", secretAccessKey: "synthetic", sessionToken: "synthetic-session", expiration: Date(timeIntervalSinceNow: 3600))
@Test @MainActor func normalAWSUseExchangesKeysWhileIAMRetainsElevatedBehavior() async throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    var actions: [String] = []
    for (command, expected) in [(["sts", "get-caller-identity"], temporaryAWS), (["iam", "list-users"], baseAWS)] {
        let result = try await AWSCredentialIssuer.resolve(baseAWS, chain: chain, arguments: command, processID: 1, validate: {}, mfa: { _ in throw AuthorizationFailure("Unexpected MFA") }, sts: { _, parameters, input in
            #expect(input == baseAWS); actions.append(parameters["Action"]!); return temporaryAWS
        })
        #expect(result == expected)
    }
    #expect(actions == ["GetSessionToken"])
}
@Test @MainActor func awsRoleChainsApplyMFAAndNeverReturnBaseKeys() async throws {
    let chain = try AWSProfileChain.parse("""
    [default]
    mfa_serial = base-mfa
    [profile dev]
    source_profile = default
    role_arn = dev-role
    mfa_serial = role-mfa
    """, selectedProfile: "dev")
    var actions: [String] = [], serials: [String] = []
    let result = try await AWSCredentialIssuer.resolve(baseAWS, chain: chain, arguments: ["iam", "list-users"], processID: 7, validate: {}, mfa: { serials.append($0); return "123456" }, sts: { _, parameters, input in
        actions.append(parameters["Action"]!)
        #expect(parameters["TokenCode"] == "123456")
        #expect(input == (actions.count == 1 ? baseAWS : temporaryAWS))
        return temporaryAWS
    })
    #expect(actions == ["GetSessionToken", "AssumeRole"])
    #expect(serials == ["base-mfa", "role-mfa"])
    #expect(result == temporaryAWS)
}
@Test @MainActor func awsIssuanceRechecksAuthorityAfterNetworkSuspension() async throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    var revoked = false
    await #expect(throws: AuthorizationFailure.self) {
        try await AWSCredentialIssuer.resolve(baseAWS, chain: chain, arguments: ["ec2", "describe-instances"], processID: 1, validate: {
            if revoked { throw AuthorizationFailure("Revoked") }
        }, mfa: { _ in "123456" }, sts: { _, _, _ in revoked = true; return temporaryAWS })
    }
}

@Test @MainActor func awsIssuanceAwaitsVerificationBeforeSendingCredentials() async throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    var checks = 0
    await #expect(throws: AuthorizationFailure.self) {
        try await AWSCredentialIssuer.resolve(baseAWS, chain: chain, arguments: ["ec2", "describe-instances"], processID: 1, validate: {
            await Task.yield()
            checks += 1
            if checks == 2 { throw AuthorizationFailure("Revoked during verification") }
        }, mfa: { _ in "123456" }, sts: { _, _, _ in
            Issue.record("Sent credentials after verification failed")
            return temporaryAWS
        })
    }
    #expect(checks == 2)
}
