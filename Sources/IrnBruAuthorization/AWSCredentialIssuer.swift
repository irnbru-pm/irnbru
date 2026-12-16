import Foundation

@MainActor public enum AWSCredentialIssuer {
    public static func resolve(_ base: AWSCredentials, chain: AWSProfileChain, arguments: [String], processID: Int32,
        validate: @MainActor () async throws -> Void, mfa: (String) throws -> String,
        sts: (String, [String: String], AWSCredentials) async throws -> AWSCredentials) async throws -> AWSCredentials {
        try await validate()
        if AWSInvocation.longLived(arguments, chain: chain) { return base }
        var credentials = base
        let first = chain.profiles[0]
        if !chain.consoleLogin && chain.sso == nil && (first.mfaSerial != nil || chain.profiles.count == 1) {
            var parameters = ["Action": "GetSessionToken", "Version": "2011-06-15", "DurationSeconds": "3600"]
            if let serial = first.mfaSerial { parameters["SerialNumber"] = serial; parameters["TokenCode"] = try mfa(serial) }
            try await validate()
            credentials = try await sts(chain.region, parameters, credentials)
        }
        for profile in chain.profiles.dropFirst() {
            guard let role = profile.roleARN else { throw AuthorizationFailure("Incomplete role chain.") }
            var parameters = ["Action": "AssumeRole", "Version": "2011-06-15", "DurationSeconds": "3600", "RoleArn": role, "RoleSessionName": "irnbru-\(processID)"]
            if let serial = profile.mfaSerial { parameters["SerialNumber"] = serial; parameters["TokenCode"] = try mfa(serial) }
            try await validate()
            credentials = try await sts(chain.region, parameters, credentials)
        }
        try await validate()
        return credentials
    }
}
