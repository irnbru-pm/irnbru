import Foundation

// Source selection is reviewed code, never inferred from an installed command name.
public enum ManagedPackage: String, Codable, Sendable, CaseIterable {
    case jq, gh, aws, gcloud, cf, fly, az, doctl, vercel, firebase, supabase, railway, keyring
    public init?(installName: String) {
        switch installName {
        case "aws", "awscli", "awscli@2": self = .aws
        case "az", "azure-cli": self = .az
        case "cloudflare-cli", "cloudflare": self = .cf
        case "firebase", "firebase-cli", "firebase-tools": self = .firebase
        case "flyctl": self = .fly
        case "gcloud", "gcloud-cli", "google-cloud-sdk": self = .gcloud
        case "vercel-cli": self = .vercel
        case "cf", "fly": return nil
        default: self.init(rawValue: installName)
        }
    }
    public var packageName: String {
        switch self {
        case .aws: "awscli"
        case .az: "azure-cli"
        case .cf: "cloudflare-cli"
        case .firebase: "firebase-cli"
        case .fly: "flyctl"
        case .gcloud: "gcloud-cli"
        default: rawValue
        }
    }
    public var name: String { self == .keyring ? "Keyring" : self == .jq ? "jq" : self == .az ? "Azure CLI" : self == .doctl ? "doctl" : self == .fly ? "flyctl" : self == .cf ? "Cloudflare CLI" : self == .gcloud ? "Google Cloud CLI" : self == .aws ? "AWS CLI" : self == .gh ? "GitHub CLI" : rawValue.capitalized + " CLI" }
    public var source: String {
        switch self {
        case .aws, .gcloud: "Vendor"
        case .jq: "Homebrew core"
        default: "IrnBru Isotope"
        }
    }
    public var candidate: Catalog? {
        SignedCLIPackage(rawValue: rawValue)?.catalog ?? ( self == .aws ? AWSCatalog.candidate : self == .gh ? .current : nil)
    }
    public func displayVersion(_ version: String) -> String {
        // AWS ships one IrnBru package revision per upstream version.
        self == .aws ? "\(version)-irnbru.1" : version
    }
    public var command: String { "/opt/bru/bin/" + rawValue }
    public var storageName: String { self == .aws ? packageName : rawValue }

    static func reservesBottleName(_ name: String) -> Bool {
        name == "bru" || (ManagedPackage(installName: name).map { $0 != .jq } ?? false)
    }
}
