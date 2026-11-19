import CryptoKit
import Foundation

public struct AWSSSOProfile: Equatable, Sendable {
    public let sessionName: String
    public let startURL: String
    public let region: String
    public let accountID: String
    public let roleName: String

    // Bind the session to its authority, not just a mutable config section name.
    public var sessionKey: String {
        SHA256.hash(data: Data([sessionName, startURL, region, "sso:account:access"].joined(separator: "\0").utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    static func parse(_ values: [String: String], sessions: [String: [String: String]]) throws -> Self? {
        guard let name = values["sso_session"] else {
            guard values["sso_account_id"] == nil, values["sso_role_name"] == nil else {
                throw AWSCredentialError.invalidConfig("SSO profiles require sso_session")
            }
            return nil
        }
        _ = try AWSProfiles.key(name)
        guard let session = sessions[name], let start = session["sso_start_url"],
              let url = URLComponents(string: start), url.scheme == "https", url.host != nil,
              url.user == nil, url.password == nil, url.port == nil, url.fragment == nil,
              start.utf8.count <= 2048,
              let region = session["sso_region"],
              region.range(of: "^[a-z]{2}(-[a-z]+)+-[0-9]+$", options: .regularExpression) != nil,
              !region.hasPrefix("cn-"), !region.hasPrefix("us-iso"),
              session["sso_registration_scopes", default: "sso:account:access"] == "sso:account:access",
              let account = values["sso_account_id"], account.utf8.count == 12,
              account.utf8.allSatisfy({ (48...57).contains($0) }),
              let role = values["sso_role_name"], !role.isEmpty, role.utf8.count <= 128,
              role.utf8.allSatisfy({ $0 >= 33 && $0 <= 126 }),
              values["source_profile"] == nil, values["role_arn"] == nil, values["mfa_serial"] == nil else {
            throw AWSCredentialError.invalidConfig("incomplete or unsupported IAM Identity Center profile/session")
        }
        return Self(sessionName: name, startURL: start, region: region, accountID: account, roleName: role)
    }
}
