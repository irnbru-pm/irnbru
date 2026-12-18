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

@Test @MainActor func elevatedAWSResultsDoNotRequireOriginalAccessKeys() async throws {
    let chain = try AWSProfileChain.parse("", selectedProfile: "default")
    // Vault's ordinary write classification differs for these operations.
    // Elevated review concerns the result, not a need to release the base key.
    let commands = [
        "codeartifact get-authorization-token", "configure export-credentials", "devicefarm create-upload",
        "ecr get-authorization-token", "ecr get-login-password", "ecr-public get-authorization-token",
        "ecr-public get-login-password", "eks get-token", "kms decrypt", "kms generate-data-key",
        "rds generate-db-auth-token", "s3 presign", "secretsmanager batch-get-secret-value",
        "secretsmanager get-secret-value", "ssm get-parameter", "ssm get-parameter-history",
        "ssm get-parameters", "ssm get-parameters-by-path", "sts assume-role"
    ]
    for command in commands {
        let args = command.components(separatedBy: " ")
        #expect(AWSInvocation.classification(args, chain: chain) == .secretDump, "\(command)")
        var actions = [String]()
        let result = try await AWSCredentialIssuer.resolve(baseAWS, chain: chain, arguments: args,
            processID: 1, validate: {}, mfa: { _ in throw AuthorizationFailure("Unexpected MFA") },
            sts: { _, parameters, input in
                #expect(input == baseAWS)
                actions.append(try #require(parameters["Action"]))
                return temporaryAWS
            })
        #expect(actions == ["GetSessionToken"] && result == temporaryAWS, "\(command)")
    }
}
