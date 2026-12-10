import Foundation

struct GenerationReceipt: Codable {
    let format: Int
    let catalog: Catalog
    init(catalog: Catalog) { format = 1; self.catalog = catalog }
}

public struct InstallationState: Codable, Sendable {
    public let installed: Catalog?
    public let candidate: Catalog
    public var installedDirectory: String? = nil
    public var installedAt: Date? = nil
    private let requiresNewerVersion: Bool
    public var updateAvailable: Bool {
        guard let installed else { return false }
        guard requiresNewerVersion else { return installed.digest != candidate.digest }
        guard let old = StableVersion(installed.version), let new = StableVersion(candidate.version) else { return false }
        return new > old
    }
    public var automaticEligible: Bool {
        guard updateAvailable, let installed, let old = StableVersion(installed.version), let new = StableVersion(candidate.version) else { return false }
        return new.major == old.major && new > old
    }
    public init(installed: Catalog?, candidate: Catalog, requiresNewerVersion: Bool = false) {
        self.installed = installed
        self.candidate = candidate
        self.requiresNewerVersion = requiresNewerVersion
    }
}

// Unrecognized versions, prereleases and same-version rebuilds require an explicit action.
struct StableVersion: Comparable {
    let major: Int; let minor: Int; let patch: Int
    init?(_ text: String) {
        let text = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts.allSatisfy({ !$0.isEmpty && ($0 == "0" || !$0.hasPrefix("0")) && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let major = Int(parts[0]), let minor = Int(parts[1]), let patch = Int(parts[2]) else { return nil }
        self.major = major; self.minor = minor; self.patch = patch
    }
    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch) }
}
