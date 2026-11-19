import Foundation

// Source selection is reviewed code, never inferred from an installed command name.
public enum ManagedPackage: String, Codable, Sendable, CaseIterable {
    case jq, gh, aws
    public init?(installName: String) {
        self.init(rawValue: ["awscli", "aws-cli"].contains(installName) ? "aws" : installName)
    }
    public var name: String { self == .aws ? "AWS CLI" : self == .gh ? "GitHub CLI" : "jq" }
    public var source: String { self == .aws ? "AWS + IrnBru" : self == .gh ? "IrnBru Isotope" : "Homebrew core" }
    public var candidate: Catalog? {
        self == .aws ? Catalog(digest: AWSCatalog.artifactDigest, version: AWSCatalog.version, size: 0) : self == .gh ? .current : nil
    }
    public var command: String { "/opt/bru/bin/" + rawValue }
}
