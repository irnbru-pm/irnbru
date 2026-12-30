import Foundation
import CryptoKit

public struct PartialInstallation: Codable, LocalizedError {
    public package(set) var succeeded: [String]
    public let failures: [String]
    public let upgrading: Bool

    public var errorDescription: String? {
        let summary = succeeded.isEmpty ? [] : [(upgrading ? "Upgraded " : "Installed ") + succeeded.joined(separator: ", ") + "."]
        return (failures + summary).joined(separator: "\n")
    }
}

public enum BottleApprovalResult: Codable, Sendable {
    case completed(String)
    case current(skipped: [String: String])
    case partial(PartialInstallation)
    case reviewDownload(BottleReview)
    case reviewCommands(BottleReview)
}

public struct BottleReview: Codable, Sendable {
    public struct RustChanges: Codable, Sendable {
        public let added: [String]
        public let removed: [String]
    }
    public struct Package: Codable, Sendable {
        public let name: String
        public let version: String
        public let generation: String
        public var goPackagePath: String? = nil
        public var downloadBytes: UInt64? = nil
        public var stagedBytes: UInt64? = nil
        public var entryCount: Int? = nil
        public var retained: Bool? = nil
        public let bottleDigest: String
        public var resolutionDigest: String? = nil
        public var plannedInputs: [ReviewedInput]? = nil
        package var formula: SandboxedFormula.Disclosure? = nil
        public var buildInputs: [ReviewedInput]? = nil
    }
    public var skippedPackages: [String: String]? = nil
    public var downloadSize: DownloadSizeRequest? = nil
    public var running: [String]? = nil
    public var postInstallHooks: [String: String]? = nil
    public var formulaSources: [String: String]? = nil
    public var formulaFiles: [String: [String]]? = nil
    public var formulaReviews: [String: FormulaPublication]? = nil
    public var removalPlanDigest: String? = nil
    public var resolved: Bool? = nil
    public var removing: Bool? = nil
    public var cleaning: Bool? = nil
    public var rustChanges: RustChanges? = nil
    public let current: Bool
    public let upgrading: Bool
    public let previous: [Package]
    public let job: UUID
    public let requested: String
    public let packages: [Package]
    public let preparationNotices: [String]?
    public let removedDestinations: [String]
    public let destinations: [String]
    public let state: String
    public let digest: String
}

// Only the daemon constructs this from its own isolated job, never from caller data.
public struct BottlePlan: Sendable {
    struct Generation: Sendable { let data: Data; let manifest: PreparedGeneration; let identity: PreparedGeneration.Identity }
    let upgrading: Bool
    let requested: String
    let requestedNames: [String]
    let generations: [Generation]
    public var commandPublicationNotices: [String] {
        generations.compactMap { item in
            guard item.identity.recipe == "homebrew-formula-v1", let formula = SandboxedFormula(item.identity.name) else { return nil }
            let commands = formula.commandPaths(in: item.manifest.entries)
            guard !commands.isEmpty, commands != ["bin/" + formula.name] else { return nil }
            let paths = commands.map { "/opt/bru/" + $0 }
            return "Install " + formula.source + "/" + formula.name + " commands at " + paths.joined(separator: ", ")
        }
    }
    let links: [String: String]
    let linkOwners: [String: String]
    let aliases: [String: String]
    let configuration: [String: BottleConfiguration]
    package static func survivingRequest(_ original: String, skipped: [String: String], batch: Bool) throws -> String {
        let roots = try requestedNames(original)
        guard skipped.isEmpty || batch, Set(skipped.keys).isSubset(of: roots),
              skipped.count < roots.count, skipped.values.allSatisfy({ message in
                  !message.isEmpty && message.utf8.count <= 1200 &&
                      message.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.union(.newlines).contains($0) }
              }) else { throw invalid() }
        return roots.filter { skipped[$0] == nil }.joined(separator: "\n")
    }

    public static func managesVariantCommands(_ name: String) -> Bool { CommandFamily.allCases.contains { $0.variants.contains(name) } }

    public static func validName(_ name: String) -> Bool {
        name.utf8.first.map({ (97...122).contains($0) || (48...57).contains($0) }) == true && name.utf8.count <= 128 && name.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || "+-_.@".utf8.contains($0)
        } && !name.hasPrefix(".") && !name.contains("..")
    }
    public static func requestedNames(_ request: String) throws -> [String] {
        guard request.utf8.count <= 8192 else { throw invalid() }
        let names = request.components(separatedBy: "\n")
        guard names.count <= maximumResolvedPackages, Set(names).count == names.count,
              names.allSatisfy({ validName($0) && !ManagedPackage.reservesBottleName($0) }) else { throw invalid() }
        return names
    }
    public init(requested: String, manifests: [Data], upgrading: Bool = false) throws {
        self.upgrading = upgrading
        requestedNames = try Self.requestedNames(requested)
        guard !manifests.isEmpty, manifests.count <= Self.maximumResolvedPackages,
              manifests.reduce(0, { $0 + $1.count }) <= Self.maximumManifestBytes else { throw Self.invalid() }
        self.requested = requested
        var values: [String: Generation] = [:], names = Set<String>()
        for data in manifests {
            let manifest = try PreparedGeneration.decode(data), identity = try manifest.descriptor()
            guard ["full-bottle-v2", "full-bottle-v3", "full-bottle-v4", "full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe), Self.validName(identity.name), !ManagedPackage.reservesBottleName(identity.name),
                  values[identity.name] == nil, names.insert(identity.name.lowercased()).inserted else { throw Self.invalid() }
            values[identity.name] = Generation(data: data, manifest: manifest, identity: identity)
        }
        var visited = Set<String>(), active = Set<String>(), ordered: [Generation] = []
        func visit(_ name: String) throws {
            guard let item = values[name], !active.contains(name) else { throw Self.invalid() }
            if visited.contains(name) { return }
            active.insert(name)
            for dependency in item.identity.dependencies {
                guard let resolved = values[dependency.name], resolved.identity.cask_binaries == nil,
                      item.identity.isVersioned || resolved.manifest.generation == dependency.generation else { throw Self.invalid() }
                if item.identity.recipe == "homebrew-formula-v1", !["full-bottle-v7", "homebrew-formula-v1"].contains(resolved.identity.recipe) {
                    throw Self.invalid()
                }
                try visit(dependency.name)
            }
            active.remove(name); visited.insert(name); ordered.append(item)
        }
        for name in requestedNames { try visit(name) }
        guard visited.count == values.count else { throw Self.invalid() }
        // Resolve each referenced command against the provider's sealed receipt once.
        var requiredCommands: [String: [String: Set<String>]] = [:]
        for item in ordered where item.identity.recipe == "full-bottle-v7" {
            for command in item.manifest.entries.compactMap(\.dependencyCommand) {
                requiredCommands[command.name, default: [:]][command.path, default: []].insert(item.identity.name)
            }
        }
        for (name, commands) in requiredCommands {
            guard let provider = values[name], provider.identity.recipe == "full-bottle-v7" else { throw Self.invalid() }
            let entries = Dictionary(uniqueKeysWithValues: provider.manifest.entries.map { ($0.path, $0) })
            for (command, consumers) in commands {
                guard let path = try? provider.manifest.resolve(command, paths: entries, name: name),
                      let executable = entries[path], executable.kind == "file", executable.executable == true else {
                    throw InstallError.conflict(consumers, "Missing dependency executable at /opt/bru/opt/" + name + "/" + command)
                }
            }
        }
        if let qt = values["qt"], qt.identity.recipe == "full-bottle-v7" {
            let references = Dictionary(grouping: qt.manifest.entries.compactMap(\.qtDependency), by: \.name)
            for (name, members) in references {
                guard let provider = values[name], provider.identity.recipe == "full-bottle-v7" else { throw Self.invalid() }
                let entries = Dictionary(uniqueKeysWithValues: provider.manifest.entries.map { ($0.path, $0) })
                for member in members {
                    guard let path = try? provider.manifest.resolve(member.path, paths: entries, name: name), entries[path] != nil else {
                        throw InstallError.conflict(["qt"], "Missing Qt dependency file in " + name + ".")
                    }
                }
            }
        }
        if let racket = values["minimal-racket"], racket.identity.recipe == "full-bottle-v7" {
            for member in racket.manifest.entries.compactMap(\.racketOpenSSL) {
                guard let provider = values["openssl@4"], provider.identity.recipe == "full-bottle-v7",
                      provider.manifest.entries.contains(where: { $0.path == member && $0.kind == "file" }) else {
                    throw InstallError.conflict(["minimal-racket"], "Missing OpenSSL library " + member)
                }
            }
        }
        if let fastlane = values["fastlane"], fastlane.identity.recipe == "full-bottle-v7",
           fastlane.manifest.entries.contains(where: \.isFastlaneNotifier) {
            let app = "terminal-notifier.app"
            guard let notifier = values["terminal-notifier"], notifier.identity.recipe == "full-bottle-v7",
                  notifier.manifest.entries.contains(where: { $0.path == app && $0.kind == "directory" }),
                  notifier.manifest.entries.contains(where: {
                      $0.path == app + "/Contents/MacOS/terminal-notifier" && $0.kind == "file" && $0.executable == true
                  }) else { throw InstallError.conflict(["fastlane"], "Missing terminal-notifier executable.") }
        }
        generations = ordered
        configuration = try Self.configuration(for: ordered)
        var owners: [String: String] = [:]
        self.links = try Self.publicLinks(ordered, owners: &owners).mapValues(Self.publishedTarget)
        self.linkOwners = owners
        var aliases: [String: String] = [:]
        for item in ordered {
            if item.identity.formula_review?.uses_keg_alias == true {
                let target = item.identity.name + "/" + item.identity.version
                let path = Self.relocationAlias("/opt/bru/pkg/" + target)
                guard aliases[path] == nil || aliases[path] == target else { throw Self.invalid() }
                aliases[path] = target
            }
            var allowed: Set<String> = [item.identity.name]
            var pending = item.identity.dependencies.map(\.name)
            while let name = pending.popLast() {
                if allowed.insert(name).inserted { pending += values[name]!.identity.dependencies.map(\.name) }
            }
            for target in item.manifest.relocations ?? [] {
                let parts = target.components(separatedBy: "/")
                guard parts.count >= 6, Array(parts.prefix(4)) == ["", "opt", "bru", "pkg"],
                      allowed.contains(parts[4]), let owner = values[parts[4]], owner.manifest.generation == parts[5],
                      parts.count == 6 || owner.manifest.entries.contains(where: { $0.path == parts.dropFirst(6).joined(separator: "/") }) else { throw Self.invalid() }
                let path = Self.relocationAlias(target)
                let relative = parts.dropFirst(4).joined(separator: "/")
                guard aliases[path] == nil || aliases[path] == relative else { throw Self.invalid() }
                aliases[path] = relative
            }
        }
        self.aliases = aliases
    }
    // Match the preparation resolver in bru/src/catalog.rs.
    static let maximumResolvedPackages = 2048
    static let maximumJournalBytes = 1024 * 1024 * 1024
    static let maximumManifestBytes = 256 * 1024 * 1024
    // Older Node receipts point npm and npx directly into the keg. Keep the
    // receipt-derived targets recognizable through upgrade and uninstall.
    static func publishedTarget(_ target: String) -> String {
        let parts = target.components(separatedBy: "/")
        if parts.count == 6, parts.prefix(3).elementsEqual(["..", "pkg", "node"]),
           parts[4] == "bin", ["npm", "npx"].contains(parts[5]) { return "bru" }
        if parts.count == 6, parts.prefix(3).elementsEqual(["..", "pkg", "go"]),
           parts.suffix(2).elementsEqual(["bin", "go"]) { return "bru" }
        return target
    }
    static func relocationAlias(_ target: String) -> String {
        let token = Data(SHA256.hash(data: Data(target.utf8)).prefix(8)).base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return "pkg/." + token
    }
    static let publicRoots: Set<String> = ["bin", "sbin", "lib", "libexec", "include", "share"]

    static func publicLinks(_ ordered: [Generation], removing: Bool = false) throws -> [String: String] {
        var owners: [String: String] = [:]
        return try publicLinks(ordered, removing: removing, owners: &owners)
    }
    private static func publicLinks(_ ordered: [Generation], removing: Bool = false, owners: inout [String: String]) throws -> [String: String] {
        var links: [String: String] = [:]
        func reserve(_ path: String, for name: String) throws {
            let key = path.precomposedStringWithCanonicalMapping.lowercased()
            if let previous = owners[key] {
                throw InstallError.conflict([previous, name], "Both packages provide /opt/bru/\(path).")
            }
            owners[key] = name
        }
        // Live configuration is published separately from ordinary public links.
        let roots = Self.publicRoots
        for item in ordered {
            try CommandFamily.allCases.first { $0.variants.contains(item.identity.name) }?.validate(item.manifest)
            let prefix = "pkg/\(item.identity.name)/\(try item.manifest.directory)"
            try reserve("opt/\(item.identity.name)", for: item.identity.name)
            links["opt/\(item.identity.name)"] = "../" + prefix
            if item.identity.bottle_tag == UVRelease.tag {
                for path in UVRelease.paths.sorted() {
                    try reserve(path, for: item.identity.name)
                    links[path] = "bru"
                }
                continue
            }
            if item.identity.name == "rustup", item.identity.recipe == "full-bottle-v7" {
                guard item.manifest.entries.contains(where: { $0.path == "libexec/bin/rustup" && $0.kind == "file" && $0.executable == true }) else { throw Self.invalid() }
                for command in RustToolchain.proxies {
                    try reserve("bin/" + command, for: item.identity.name)
                    links["bin/" + command] = "bru"
                }
            }
            let exports: [(String, String)]
            if item.identity.postgresql_links == true {
                exports = try postgresqlExports(item)
            } else if item.identity.keg_only == true {
                // Homebrew's older Python bootstrap explicitly exports these two commands.
                guard item.identity.recipe == "full-bottle-v7",
                      ["python@3.10", "python@3.11"].contains(item.identity.name) else { continue }
                let version = item.identity.name.dropFirst("python@".count)
                let commands = ["bin/pip\(version)", "bin/wheel\(version)"]
                exports = item.manifest.entries.compactMap { entry in
                    guard commands.contains(entry.path), entry.kind == "file", entry.executable == true else { return nil }
                    return (entry.path, entry.path)
                }
            } else if item.identity.recipe == "npm-global-v1" {
                exports = try NpmPackage.fromStoreName(item.identity.name).exports(item.manifest)
            } else if let binaries = item.identity.cask_binaries {
                exports = binaries.map { ("bin/" + $0.key, $0.value) }
            } else {
                exports = item.manifest.entries.compactMap { entry in
                    let parts = entry.path.components(separatedBy: "/")
                    if item.identity.recipe == "homebrew-formula-v1", ["bin", "sbin"].contains(parts[0]),
                       entry.kind == "file", entry.executable == false { return nil }
                    guard roots.contains(parts[0]), !(["full-bottle-v7", "homebrew-formula-v1"].contains(item.identity.recipe) && parts[0] == "libexec"),
                          !(item.identity.name == "qt" && item.identity.recipe == "full-bottle-v7" && entry.qtDependency != nil),
                          parts.count > 1, entry.kind != "directory" else { return nil }
                    return (entry.path, entry.path)
                }
            }
            for (destination, source) in exports {
                let parts = destination.components(separatedBy: "/")
                let path = destination.lowercased()
                let command = parts[0] == "bin" || (item.identity.recipe == "homebrew-formula-v1" && parts[0] == "sbin")
                if command, let family = CommandFamily.ownersByPath["bin/" + parts[1].lowercased()] {
                    guard family.paths.contains(destination), family.variants.contains(item.identity.name) else {
                        throw InstallError.conflict([item.identity.name], "Reserved command /opt/bru/\(destination).")
                    }
                }
                guard path != PixbufCache.path, !PixbufCache.path.hasPrefix(path + "/"), !path.hasPrefix(PixbufCache.path + "/"),
                      !SharedIndex.allCases.contains(where: { $0.path == path || $0.path.hasPrefix(path + "/") || path.hasPrefix($0.path + "/") }),
                      !MIMEIndex.reserves(path),
                      !(parts[0] == "libexec" && parts[1] == "irnbru"),
                      !(command && ["bru", "bru-gpg", "cloudflare", "gcloud", "gh", "aws", "av", "av-gpg"].contains(parts[1].lowercased())),
                      (!command || parts[1].lowercased() != "cf" || item.identity.name == "cf"),
                      (removing || !command || !["fly", "flyctl", "az", "azure-cli", "doctl", "vercel", "vc", "vercel-cli", "firebase-cli", "firebase-tools", "firebase", "hog", "supabase", "railway", "keyring"].contains(parts[1].lowercased())) else {
                    throw InstallError.conflict([item.identity.name], "Reserved destination /opt/bru/\(destination).")
                }
                try reserve(destination, for: item.identity.name)
                links[destination] = String(repeating: "../", count: parts.count - 1) + prefix + "/" + source
            }
        }
        // A leaf link cannot also be another package's parent directory.
        for (path, owner) in owners {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                if let other = owners[parent] {
                    throw InstallError.conflict([owner, other], "A link conflicts with directory /opt/bru/\(parent).")
                }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return links
    }
    private static func postgresqlExports(_ item: Generation) throws -> [(String, String)] {
        let name = item.identity.name
        guard let major = PreparedGeneration.postgresqlMajor(name, version: item.identity.version) else { throw invalid() }
        let directories = ["include", "lib", "share"]
        let entries = item.manifest.entries
        let roots = Set(entries.filter { $0.kind == "directory" }.map(\.path))
        guard roots.contains("bin"), directories.allSatisfy({ roots.contains($0 + "/postgresql") }) else { throw invalid() }
        return entries.compactMap { entry in
            let parts = entry.path.split(separator: "/", maxSplits: 2)
            guard entry.kind != "directory", parts.last != ".DS_Store" else { return nil }
            if parts.count == 2, parts[0] == "bin" {
                return ("bin/\(parts[1])-\(major)", entry.path)
            }
            if parts.count == 3, parts[1] == "postgresql", directories.contains(String(parts[0])),
               !parts[2].split(separator: "/").contains(".DS_Store") {
                return ("\(parts[0])/\(name)/\(parts[2])", entry.path)
            }
            return nil
        }
    }
    public func review(job: UUID, state: String, running: [String] = [], changes: [String] = [], previous: [BottleReview.Package] = [], removedDestinations: [String] = [], current: Bool = false, addingPythonAlias: Bool = false, selectedCommands: [String: String] = [:]) throws -> BottleReview {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        var notices = commandPublicationNotices + changes
        let packages = generations.map { item in
            let identity = item.identity
            var notes = (identity.preparation_notices ?? [])[...]
            let formula = SandboxedFormula.disclosure(for: identity.name, tag: identity.bottle_tag, url: identity.bottle_url, notices: &notes)
            notices += notes.map { "\(identity.goPackagePath ?? identity.name): \($0)" }
            return BottleReview.Package(name: identity.name, version: identity.version,
                generation: item.manifest.generation, goPackagePath: identity.goPackagePath,
                stagedBytes: item.manifest.entries.reduce(0) { $0 + UInt64($1.size ?? 0) },
                entryCount: item.manifest.entries.count, bottleDigest: identity.bottle_digest, formula: formula)
        }
        var destinations = (Array(links.keys) + Array(aliases.keys) + Array(configuration.keys)).sorted().map { "/opt/bru/" + $0 }
        destinations += tapStateDirectories.keys.sorted().map { "/opt/bru/var/" + $0 }
        if installsDBus { destinations.append("/opt/bru/" + Self.dbusMachineID) }
        if generations.contains(where: { $0.identity.recipe == "npm-global-v1" && $0.identity.name == "npm.npm" }) {
            destinations += ["/opt/bru/bin/npm", "/opt/bru/bin/npx"]
        }
        if addingPythonAlias { destinations.append("/opt/bru/bin/python → python3") }
        for (path, winner) in selectedCommands.sorted(by: { $0.key < $1.key }) {
            destinations.removeAll { $0 == "/opt/bru/" + path }
            destinations.append("/opt/bru/\(path) → /opt/bru/opt/\(winner)/\(path)")
        }
        // Hash exact prepared manifests as well as identities, state and public links.
        struct Binding: Encodable {
            let running: [String]; let upgrading: Bool; let job: UUID; let requested: String; let manifests: [String]; let links: [String: String]; let state: String
        }
        let digest = TreeManifest.hash(try encoder.encode(Binding(running: running, upgrading: upgrading, job: job, requested: requested,
            manifests: generations.map { TreeManifest.hash($0.data) }, links: links, state: state)))
        let formulaReviews = Dictionary(uniqueKeysWithValues: generations.compactMap { item in
            item.identity.formula_review.map { (item.identity.name, $0) }
        })
        let formulaFiles = Dictionary(uniqueKeysWithValues: generations.filter { formulaReviews[$0.identity.name] != nil }.map { item in
            (item.identity.name, item.manifest.entries.filter { $0.kind != "directory" }.map(\.path))
        })
        return BottleReview(running: running.isEmpty ? nil : running, formulaFiles: formulaFiles.isEmpty ? nil : formulaFiles, formulaReviews: formulaReviews.isEmpty ? nil : formulaReviews, current: current, upgrading: upgrading, previous: previous, job: job, requested: requested, packages: packages,
                            preparationNotices: notices, removedDestinations: removedDestinations, destinations: destinations, state: state, digest: digest)
    }
    static func invalid() -> InstallError { .message("Incomplete, conflicting or unsupported bottle plan.") }
}
