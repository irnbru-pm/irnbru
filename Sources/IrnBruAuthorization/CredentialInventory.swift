import Foundation
import Security

extension CredentialTool {
    public var oauthService: VaultStore.CredentialService? {
        switch self {
        case .az: .az
        case .cf: .cf
        case .doctl: .doctl
        case .firebase: .firebase
        case .fly: .fly
        case .gcloud: .gcloud
        case .railway: .railway
        case .supabase: .supabase
        case .vercel: .vercel
        case .aws, .gh, .gpg, .ssh: nil
        }
    }
}

extension VaultStore.CredentialService {
    public func profileName(_ key: String) -> String? {
        switch self {
        case .az, .doctl, .firebase, .railway, .supabase, .vercel: CloudSessionContext.profile(forKey: key)
        case .cf: CloudflareContext.profile(forKey: key)
        case .fly: FlyContext.app(forKey: key)
        case .gcloud: GcloudContext.account(forKey: key)
        case .awsLogin, .awsSSO, .general: nil
        }
    }

    func summary(_ attributes: [String: Any]) throws -> SecretSummary {
        guard let key = attributes[kSecAttrAccount as String] as? String else {
            throw AuthorizationFailure("Missing Keychain account.")
        }
        var result = try SecretSummary(attributes: attributes)
        switch self {
        case .general:
            if key.hasPrefix("secret/") {
                result.owner = "Named secret"
            } else if key.hasPrefix("GH_TOKEN_") {
                result.owner = CredentialTool.gh.title
                result.displayName = "gh/" + key
            } else if let profile = AWSProfiles.name(forKey: key) {
                result.owner = CredentialTool.aws.title
                result.displayName = "aws/profile/" + profile
            } else if let slot = GPGConfiguration.slot(forAccount: key) {
                result.owner = CredentialTool.gpg.title
                result.displayName = "gpg/" + String(slot)
            } else if key == sshCredentialSecretName || key.hasPrefix(sshCredentialSecretName + "_") {
                result.owner = CredentialTool.ssh.title
                result.displayName = "ssh/" + key
            } else {
                result.displayName = "credentials/" + key
            }
        case .awsLogin:
            result.owner = "AWS console login"
            result.displayName = "aws/login/" + key
        case .awsSSO:
            result.owner = "AWS IAM Identity Center"
            result.displayName = "aws/sso/" + key
        default:
            guard let tool = CredentialTool.allCases.first(where: { $0.oauthService == self }) else {
                throw AuthorizationFailure("Missing tool for credential service.")
            }
            result.owner = tool.title
            if self == .fly, key == "FLY_ACCESS_TOKEN" {
                result.displayName = "fly/login"
            } else if let profile = profileName(key) {
                let prefix = self == .fly ? "fly/app/" : tool.rawValue + "/"
                result.displayName = prefix + profile
            } else {
                result.displayName = tool.rawValue + "/key/" + key
            }
        }
        return result
    }
}

extension VaultStore {
    public static func allCredentialSummaries() throws -> [SecretSummary] {
        return try CredentialService.allCases.flatMap { service in
            try service.store.itemAttributes().map { try service.summary($0) }
        }.sorted { ($0.owner ?? "", $0.displayName ?? $0.name) < ($1.owner ?? "", $1.displayName ?? $1.name) }
    }
}
