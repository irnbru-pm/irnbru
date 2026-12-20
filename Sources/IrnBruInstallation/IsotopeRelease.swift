import Foundation

/// Only the repositories and asset names reviewed in this build are eligible.
/// Release metadata can select a newer payload, never a new trust requirement.
extension ManagedPackage {
    public var isotopeRepository: String? {
        switch self {
        case .aws, .jq: nil
        case .gh: "irnbru-pm/gh-cli"
        case .az: "irnbru-pm/azure-cli"
        case .fly: "irnbru-pm/flyctl"
        case .firebase: "irnbru-pm/firebase-tools"
        case .railway: "irnbru-pm/railway-cli"
        case .supabase: "irnbru-pm/supabase-cli"
        default: "irnbru-pm/" + rawValue
        }
    }

    public var manifestURL: URL? {
        guard let isotopeRepository else { return nil }
        let file = self == .cf ? "cf-release.json" : "manifest.json"
        return URL(string: "https://github.com/\(isotopeRepository)/releases/latest/download/\(file)")
    }

    func version(of catalog: Catalog) -> IsotopeVersion? {
        // Older gh receipts recorded only the upstream version.
        if self == .gh, catalog.digest == Catalog.current.digest {
            return IsotopeVersion(URL(string: Catalog.downloadURL)!.deletingLastPathComponent().lastPathComponent)
        }
        return IsotopeVersion(catalog.version)
    }

    public func validate(_ catalog: Catalog) throws {
        guard let floor = candidate else { throw InstallError.message("Unknown release source.") }
        if catalog == floor { return }
        guard let manifest = catalog.isotope, try manifest.candidate(for: self) == catalog else {
            throw InstallError.message("Unrecognized Isotope release.")
        }
    }
}

extension Catalog {
    /// Keep the original tag in signed release identities and on-disk receipts.
    public var displayVersion: String {
        version.replacingOccurrences(of: "-irnbru.", with: "+bru.")
    }
}

struct IsotopeVersion: Comparable {
    let upstream: StableVersion
    let rc: Int?
    let revision: Int

    init?(_ version: String) {
        let text = version.hasPrefix("v") ? String(version.dropFirst()) : version
        let parts = text.components(separatedBy: text.contains("+bru.") ? "+bru." : "-irnbru.")
        let base = parts[0].components(separatedBy: "-rc.")
        guard parts.count <= 2, base.count <= 2, !base[0].hasPrefix("v"),
              let upstream = StableVersion(base[0]) else { return nil }
        self.upstream = upstream
        func number(_ s: String) -> Int? {
            guard let n = Int(s), n > 0, String(n) == s else { return nil }
            return n
        }
        if base.count == 2 {
            guard let n = number(base[1]) else { return nil }
            rc = n
        } else { rc = nil }
        if parts.count == 2 {
            guard let n = number(parts[1]) else { return nil }
            revision = n
        } else { revision = 0 }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.upstream != rhs.upstream { return lhs.upstream < rhs.upstream }
        if lhs.rc != rhs.rc { return lhs.rc != nil && (rhs.rc == nil || lhs.rc! < rhs.rc!) }
        return lhs.revision < rhs.revision
    }
}

public struct IsotopeRelease: Codable, Equatable, Sendable {
    let schema: Int
    let package, repository, release, artifact, sha256, identifier, team: String
    let approval_service, architecture, minimum_macos: String?
    let source_commit: String
    let size, revision: Int
    let cdhash: String?

    public var url: String { "https://github.com/\(repository)/releases/download/\(release)/\(artifact)" }

    public func candidate(for tool: ManagedPackage) throws -> Catalog {
        let name = tool.rawValue
        let service = "dev.mxcl.irnbru." + (tool == .gh ? "approval" : name + "-approval")
        func hash(_ text: String) -> Bool {
            text.utf8.count == 40 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
        guard schema == 1, repository == tool.isotopeRepository, package == (tool == .fly ? "flyctl" : name),
              team == "ZU76A67LGU", identifier == "dev.mxcl.irnbru." + name, (approval_service ?? (tool == .gcloud ? service : "")) == service,
              (architecture ?? (tool == .gcloud ? "arm64" : "")) == "arm64",
              (minimum_macos ?? (tool == .gcloud ? "27.0" : "")) == "27.0", (tool == .hog ? Catalog.validDigest(source_commit) : hash(source_commit)),
              artifact == name + "-darwin-arm64" + (tool == .gh ? "" : ".tar.gz"),
              (1...134217728).contains(size), Catalog.validDigest(sha256),
              cdhash.map(hash) ?? (tool == .gh || tool == .fly),
              release.hasPrefix("v"), release.utf8.count <= 64, let version = IsotopeVersion(release),
              version.revision == revision, revision > 0, version.rc == nil || tool == .cf,
              let floor = tool.candidate, let minimum = tool.version(of: floor), version >= minimum else {
            throw InstallError.message("Incompatible \(tool.name) release manifest.")
        }
        if version == minimum {
            guard sha256 == floor.digest, size == floor.size else { throw InstallError.message("Release was replaced.") }
            return floor
        }
        // Published before the launcher fix in #67. A higher upstream version alone is insufficient.
        if tool == .railway, version < IsotopeVersion("5.90.8+bru.2")! {
            throw InstallError.message("Railway requires the API host and denial fix.")
        }
        guard sha256 != floor.digest else { throw InstallError.message("Unexpected duplicate release.") }
        return Catalog(digest: sha256, version: tool == .gh ? release : String(release.dropFirst()), size: size, isotope: self)
    }
}

extension ManagedPackage {
    func canReplace(_ active: Catalog, with next: Catalog) -> Bool {
        guard let old = version(of: active), let new = version(of: next) else { return false }
        return new > old || (new == old && next.digest == active.digest)
    }
}
