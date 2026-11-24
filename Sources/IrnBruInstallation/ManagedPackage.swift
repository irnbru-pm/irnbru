import Foundation

// Source selection is reviewed code, never inferred from an installed command name.
public enum ManagedPackage: String, Codable, Sendable, CaseIterable {
    case jq, gh, aws, gcloud, cf, fly
    public init?(installName: String) {
        self.init(rawValue: installName == "awscli" ? "aws" : installName == "flyctl" ? "fly" : installName)
    }
    public var name: String { self == .fly ? "Fly.io CLI" : self == .cf ? "Cloudflare CLI" : self == .gcloud ? "Google Cloud CLI" : self == .aws ? "AWS CLI" : self == .gh ? "GitHub CLI" : "jq" }
    public var source: String { self == .aws ? "AWS + IrnBru" : self == .gh || self == .fly || self == .cf || self == .gcloud ? "IrnBru Isotope" : "Homebrew core" }
    public var candidate: Catalog? {
        self == .fly ? SignedCLIPackage.fly.catalog : self == .cf ? SignedCLIPackage.cf.catalog : self == .gcloud ? SignedCLIPackage.gcloud.catalog : self == .aws ? Catalog(digest: AWSCatalog.artifactDigest, version: AWSCatalog.version, size: 0) : self == .gh ? .current : nil
    }
    public var command: String { "/opt/bru/bin/" + rawValue }
}
