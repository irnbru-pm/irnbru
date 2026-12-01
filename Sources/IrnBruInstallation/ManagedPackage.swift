import Foundation

// Source selection is reviewed code, never inferred from an installed command name.
public enum ManagedPackage: String, Codable, Sendable, CaseIterable {
    case jq, gh, aws, gcloud, cf, fly, az, doctl, vercel, firebase, supabase, railway, keyring
    public init?(installName: String) {
        if ["vc", "vercel-cli"].contains(installName) { self = .vercel; return }
        if ["firebase-cli", "firebase-tools"].contains(installName) { self = .firebase; return }
        self.init(rawValue: installName == "azure-cli" ? "az" : installName == "awscli" ? "aws" : installName == "flyctl" ? "fly" : installName)
    }
    public var name: String { self == .keyring ? "Keyring" : self == .jq ? "jq" : self == .az ? "Azure CLI" : self == .doctl ? "doctl" : self == .fly ? "flyctl" : self == .cf ? "Cloudflare CLI" : self == .gcloud ? "Google Cloud CLI" : self == .aws ? "AWS CLI" : self == .gh ? "GitHub CLI" : rawValue.capitalized + " CLI" }
    public var source: String {
        switch self {
        case .aws, .gcloud: "Vendor’d w/IrnBru stubs"
        case .jq: "Homebrew core"
        default: "IrnBru Isotope"
        }
    }
    public var candidate: Catalog? {
        SignedCLIPackage(rawValue: rawValue)?.catalog ?? ( self == .aws ? Catalog(digest: AWSCatalog.artifactDigest, version: AWSCatalog.version, size: 0) : self == .gh ? .current : nil)
    }
    public var command: String { "/opt/bru/bin/" + rawValue }
}
