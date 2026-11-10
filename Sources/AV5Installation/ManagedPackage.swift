import Foundation

// Source selection is reviewed code, never inferred from an installed command name.
public enum ManagedPackage: String, Codable, Sendable, CaseIterable {
    case jq, gh
    public var name: String { self == .gh ? "GitHub CLI" : "jq" }
    public var source: String { self == .gh ? "Automic Vault Isotope" : "Homebrew core" }
    public var candidate: Catalog { self == .gh ? .current : JQCatalog.candidate }
    public var command: String { "/opt/irnbru/bin/" + rawValue }
}
