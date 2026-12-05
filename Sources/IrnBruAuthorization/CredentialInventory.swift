import Foundation
import Security

extension CredentialTool {
    /// These managed CLIs enroll existing users through the provider's login flow.
    public var freshLoginCommand: String? {
        switch self {
        case .az, .firebase, .railway, .supabase, .vercel: "/opt/bru/bin/\(rawValue) login"
        case .cf, .doctl: "/opt/bru/bin/\(rawValue) auth login"
        case .fly: "/opt/bru/bin/flyctl auth login"
        case .aws, .gh, .gcloud, .keyring, .ssh, .gpg: nil
        }
    }

    public var oauthService: VaultStore.CredentialService? {
        switch self {
        case .keyring: .keyring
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
        case .keyring: KeyringEntry(key: key)?.key
        case .awsLogin, .awsSSO, .general: nil
        }
    }
}
