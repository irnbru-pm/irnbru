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
            if key.hasPrefix("secret/") { result.owner = "Named secret" }
            else if key.hasPrefix("GH_TOKEN_") {
                result.owner = CredentialTool.gh.title
            } else if let profile = AWSProfiles.name(forKey: key) {
                result.owner = CredentialTool.aws.title
                result.displayName = profile
            } else if let slot = GPGConfiguration.slot(forAccount: key) {
                result.owner = CredentialTool.gpg.title
                result.displayName = "Signing key " + String(slot)
            } else if key == sshCredentialSecretName || key.hasPrefix(sshCredentialSecretName + "_") { result.owner = CredentialTool.ssh.title }
        case .awsLogin: result.owner = "AWS console login"
        case .awsSSO: result.owner = "AWS IAM Identity Center"
        default:
            result.owner = CredentialTool.allCases.first { $0.oauthService == self }?.title
            result.displayName = profileName(key)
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
