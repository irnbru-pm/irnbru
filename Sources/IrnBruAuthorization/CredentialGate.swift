import Foundation

extension CredentialTool {
    public var hasCredentialGates: Bool {
        switch self {
        case .aws, .gh, .gcloud, .cf, .doctl, .hog, .supabase, .vercel, .keyring: true
        case .az, .firebase, .fly, .railway, .ssh, .gpg: false
        }
    }

    // Use the credential inventory identity, never a presentation label or row number.
    public func gateID(profile: String) -> String { rawValue + "/" + profile }

    public func ownsCredentialGate(_ id: String) -> Bool {
        guard hasCredentialGates, id.hasPrefix(rawValue + "/") else { return false }
        let name = String(id.dropFirst(rawValue.count + 1))
        guard !name.isEmpty, name.utf8.count <= 512, name.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        switch self {
        case .aws: return (try? AWSProfiles.key(name)) != nil
        case .gh: return name.hasPrefix("GH_TOKEN_")
        case .keyring: return KeyringEntry(key: name) != nil
        case .gcloud: return name.utf8.count <= 240
        case .cf: return name.wholeMatch(of: /[a-zA-Z0-9_-]{1,64}/) != nil
        default: return (try? CloudSessionContext(profile: name).key(for: self)) != nil
        }
    }

    package func credentialGate(key: String, awsChain: AWSProfileChain? = nil) throws -> String {
        let name: String? = switch self {
        case .aws: awsChain?.selected.name
        case .gh: key
        default: oauthService?.profileName(key)
        }
        guard let name, ownsCredentialGate(gateID(profile: name)) else {
            throw AuthorizationFailure("Invalid credential gate.")
        }
        return gateID(profile: name)
    }
}
