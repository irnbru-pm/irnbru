import Foundation
import CProcessInfo

struct TapMetadata: Codable, Sendable, Equatable {
    let desc: String?
    let homepage: String?

    func valid(for name: String) -> Bool {
        SandboxedFormula(name) != nil &&
            [desc, homepage].compactMap { $0 }.allSatisfy {
                !$0.isEmpty && $0.utf8.count <= 2048 && $0.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control }
            }
    }
}

// Structural validation is not provenance or permission to publish this generation.
public struct PreparedGeneration: Codable, Sendable {
    public struct Dependency: Codable, Sendable { let name: String; let generation: String? }
    public struct Identity: Codable, Sendable {
        var isVersioned: Bool { recipe == "uv-python-v1" || recipe == "full-bottle-v7" || recipe == "binary-cask-v1" || recipe == "homebrew-formula-v1" }
        var usesInstallRevision: Bool {
            // CA bottles can be rebuilt with a new reviewed script at the same
            // version. Unlike relocated binaries, their data uses no fixed keg path.
            (recipe == "full-bottle-v7" && name == "ca-certificates") ||
                ["npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(recipe)
        }
        let recipe: String
        let name: String
        let version: String
        let bottle_url: String
        let bottle_digest: String
        let bottle_tag: String
        var version_scheme: UInt64? = nil
        let metadata_digest: String
        let dependencies: [Dependency]
        let preparation_digest: String?
        let preparation_notices: [String]?
        var formula_review: FormulaPublication? = nil
        var service: BottleService? = nil
        var tap_metadata: TapMetadata? = nil
        var tap_conflicts: [String]? = nil
        var cask_binaries: [String: String]? = nil
        var postgresql_links: Bool? = nil
        var keg_only: Bool? = nil

        func hasPreparationNotice(_ notice: String) -> Bool {
            let notices = preparation_notices ?? []
            return notices.contains(notice) || notices.contains("# " + notice)
        }
    }
    public struct Entry: Codable, Sendable {
        let path: String
        let kind: String
        let digest: String?
        let size: Int?
        let executable: Bool?
        var owner_writable: Bool? = nil
        // A private tool in a bottled keg can link to a declared dependency's bin.
        // Reject traversal through intermediate components when recognizing a relative target.
        var dependencyCommand: (name: String, path: String)? {
            guard kind == "symlink", path.hasPrefix("libexec/"), let target else { return nil }
            let prefix: String
            if target.hasPrefix("/") { prefix = "/opt/bru/opt/" }
            else {
                // pkg/<name>/<version> plus the link's parent inside the keg.
                let levels = 2 + path.components(separatedBy: "/").count
                prefix = String(repeating: "../", count: levels) + "opt/"
            }
            guard target.hasPrefix(prefix) else { return nil }
            let parts = target.dropFirst(prefix.count).components(separatedBy: "/")
            guard parts.count == 3, BottlePlan.validName(parts[0]), parts[1] == "bin",
                  PreparedGeneration.component(parts[2]) else { return nil }
            return (parts[0], "bin/" + parts[2])
        }
        var qtDependency: (name: String, path: String)? {
            guard kind == "symlink", let target, path.contains("/"), let root = path.split(separator: "/").first,
                  ["Frameworks", "bin", "include", "lib", "libexec", "share"].contains(root) else { return nil }
            let prefix = String(repeating: "../", count: 2 + path.components(separatedBy: "/").count) + "opt/"
            guard target.hasPrefix(prefix) else { return nil }
            let parts = target.dropFirst(prefix.count).split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            let member = root == "Frameworks" ? "lib/" + path.dropFirst("Frameworks/".count) : path
            guard parts.count == 2, parts[0].hasPrefix("qt"), parts[0] != "qt",
                  BottlePlan.validName(String(parts[0])), parts[1] == member else { return nil }
            return (String(parts[0]), member)
        }
        var racketOpenSSL: String? {
            guard kind == "symlink",
                  ["lib/racket/libssl.4.dylib", "lib/racket/libcrypto.4.dylib"].contains(path) else { return nil }
            let member = "lib/" + path.dropFirst("lib/racket/".count)
            guard target == "../../../../../opt/openssl@4/" + member ||
                  target == "/opt/bru/opt/openssl@4/" + member else { return nil }
            return member
        }
        var isFastlaneNotifier: Bool {
            kind == "symlink"
                && path == "libexec/gems/terminal-notifier-3.1.0/vendor/terminal-notifier/terminal-notifier.app"
                && target == "../../../../../../../../opt/terminal-notifier/terminal-notifier.app"
        }
        var sealedMode: mode_t { (executable == true ? 0o555 : 0o444) | (owner_writable == true ? 0o200 : 0) }
        let target: String?
    }
    let format: Int
    let identity: String
    let entries: [Entry]
    var relocations: [String]? = nil
    var installDirectory: String? = nil
    var generation: String { TreeManifest.hash(Data(identity.utf8)) }

    var directory: String {
        get throws {
            let value = try descriptor()
            return installDirectory ?? (value.isVersioned ? value.version : generation)
        }
    }

    static let maximumReceiptBytes = 128 * 1024 * 1024

    public static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumReceiptBytes else { throw invalid() }
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.format == 1, value.identity.utf8.count <= 2 * 1024 * 1024,
              !value.entries.isEmpty else { throw invalid() }
        let identity = try value.descriptor()
        if let directory = value.installDirectory {
            guard identity.usesInstallRevision, Self.isInstallDirectory(directory, version: identity.version) else { throw invalid() }
        }
        if let service = identity.service {
            guard identity.recipe == "full-bottle-v7", service.valid else { throw invalid() }
        }
        if let evidence = identity.formula_review {
            guard identity.recipe == "homebrew-formula-v1", evidence.valid(for: identity) else { throw invalid() }
        } else if value.identity.utf8.count > 128 * 1024 { throw invalid() }
        guard value.entries.count <= 1_000_000 else { throw invalid() }
        guard (value.relocations ?? []).count <= 4096, value.relocations == nil || identity.recipe == "full-bottle-v6" else { throw invalid() }
        guard ["full-bottle-v1", "full-bottle-v2", "full-bottle-v3", "full-bottle-v4", "full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe), component(identity.name), component(identity.version),
              component(identity.bottle_tag), Catalog.validDigest(identity.bottle_digest), Catalog.validDigest(identity.metadata_digest),
              identity.dependencies.count <= 2048 else { throw invalid() }
        guard identity.tap_metadata?.valid(for: identity.name) != false, SandboxedFormula.validConflicts(identity.tap_conflicts, for: identity.name, cask: identity.cask_binaries != nil) else { throw invalid() }
        if identity.isVersioned {
            guard value.relocations == nil, identity.keg_only != nil else { throw invalid() }
        }
        if let links = identity.postgresql_links {
            guard links, identity.recipe == "full-bottle-v7", identity.keg_only == true,
                  Self.postgresqlMajor(identity.name, version: identity.version) != nil else { throw invalid() }
        }
        let notices = identity.preparation_notices ?? []
        guard notices.count <= 32, notices.allSatisfy(Self.validNotice),
              notices.isEmpty || ["full-bottle-v5", "full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe) else { throw invalid() }
        if ["full-bottle-v6", "full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1", "uv-python-v1", "npm-global-v1", "go-tool-v1", "cargo-tool-v1", "rust-toolchain-v1"].contains(identity.recipe) {
            guard let digest = identity.preparation_digest, Catalog.validDigest(digest) else { throw invalid() }
        } else if identity.recipe == "full-bottle-v5" {
            guard identity.preparation_digest == nil else { throw invalid() }
        } else if identity.recipe == "full-bottle-v4" {
            guard ["node", "openssl@4"].contains(identity.name), identity.preparation_digest == nil else { throw invalid() }
        } else if identity.recipe == "full-bottle-v3" {
            guard ["ca-certificates", "openssl@4", "node", "uvwasi"].contains(identity.name) else { throw invalid() }
            if identity.name == "ca-certificates" {
                guard let digest = identity.preparation_digest, Catalog.validDigest(digest),
                      value.entries.contains(where: { $0.path == "runtime/cert.pem" && $0.kind == "file" && $0.digest == digest }) else { throw invalid() }
            } else {
                guard identity.preparation_digest == nil else { throw invalid() }
            }
        } else if identity.preparation_digest != nil { throw invalid() }
        guard (identity.recipe == "binary-cask-v1") == (identity.cask_binaries != nil) else { throw invalid() }
        guard (identity.recipe == "cargo-tool-v1") == identity.name.hasPrefix("cargo.") else { throw invalid() }
        guard (identity.recipe == "uv-python-v1") == identity.name.hasPrefix("uv-python@") else { throw invalid() }
        guard (identity.recipe == "go-tool-v1") == identity.name.hasPrefix("go.") else { throw invalid() }
        guard (identity.recipe == "npm-global-v1") == identity.name.hasPrefix("npm.") else { throw invalid() }
        guard (identity.recipe == "rust-toolchain-v1") == identity.name.hasPrefix("rustup.") else { throw invalid() }
        let live = SandboxedFormula(identity.name)
        guard (identity.recipe == "homebrew-formula-v1") == identity.name.hasPrefix("formula.") else { throw invalid() }
        if identity.name == "mise" || identity.bottle_tag == MiseRelease.tag {
            guard identity.bottle_tag == MiseRelease.tag else { throw invalid() }
            try MiseRelease.validate(value, identity)
        } else if identity.name == "uv" || identity.bottle_tag == UVRelease.tag {
            guard identity.bottle_tag == UVRelease.tag else { throw invalid() }
            try UVRelease.validate(value, identity)
        } else if identity.recipe == "homebrew-formula-v1" {
            guard let live, identity.keg_only == false,
                  live.valid(version: identity.version, url: identity.bottle_url, tag: identity.bottle_tag, notices: notices),
                  live.valid(entries: value.entries) else { throw invalid() }
        } else if identity.recipe == "rust-toolchain-v1" {
            guard identity.keg_only == true, identity.dependencies.isEmpty, identity.bottle_tag == "rustup",
                  identity.bottle_url == "https://static.rust-lang.org/dist",
                  value.entries.allSatisfy({ $0.owner_writable != true && ["bin", "lib", "libexec", "share", "etc"].contains(String($0.path.split(separator: "/").first ?? "")) }),
                  ["bin/rustc", "bin/cargo", "bin/rustdoc"].allSatisfy({ path in value.entries.contains(where: { $0.path == path && $0.kind == "file" && $0.executable == true }) })
            else { throw invalid() }
        } else if identity.recipe == "cargo-tool-v1" {
            try CargoTool.validate(value, identity: identity)
        } else if identity.recipe == "uv-python-v1" {
            try UVPython(identity.version).validate(value, identity)
        } else if identity.recipe == "go-tool-v1" {
            try GoTool.validate(value, identity: identity)
        } else if identity.recipe == "npm-global-v1" {
            let package = try NpmPackage.fromStoreName(identity.name)
            guard identity.dependencies.isEmpty, identity.keg_only == false, identity.bottle_tag == "npm",
                  identity.bottle_url == "https://registry.npmjs.org/" + package.name else { throw invalid() }
        } else if let commands = identity.cask_binaries {
            guard identity.keg_only == false,
                  identity.dependencies.isEmpty, validCask(commands, name: identity.name, url: identity.bottle_url) else { throw invalid() }
        } else {
            let prefix = "https://ghcr.io/v2/homebrew/core/", suffix = "/blobs/sha256:" + identity.bottle_digest
            guard identity.bottle_url.hasPrefix(prefix), identity.bottle_url.hasSuffix(suffix) else { throw invalid() }
            let repository = String(identity.bottle_url.dropFirst(prefix.count).dropLast(suffix.count))
            guard !repository.isEmpty, repository.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ component(String($0)) }) else { throw invalid() }
        }
        var dependencies = Set<String>()
        for dependency in identity.dependencies {
            guard component(dependency.name), dependency.name != identity.name, (identity.isVersioned ? dependency.generation == nil : dependency.generation.map(Catalog.validDigest) == true),
                  dependencies.insert(dependency.name.lowercased()).inserted else { throw invalid() }
        }
        var paths: [String: Entry] = [:], normalized = Set<String>()
        for entry in value.entries {
            guard safePath(entry.path), paths[entry.path] == nil,
                  normalized.insert(entry.path.precomposedStringWithCanonicalMapping.lowercased()).inserted else { throw invalid() }
            switch entry.kind {
            case "file":
                guard let size = entry.size, size >= 0, size <= IRNBRU_MAX_BOTTLE_FILE_BYTES,
                      let digest = entry.digest, Catalog.validDigest(digest), entry.executable != nil, entry.target == nil else { throw invalid() }
            case "directory":
                guard entry.size == nil, entry.digest == nil, entry.owner_writable == nil, entry.executable == nil, entry.target == nil else { throw invalid() }
            case "symlink":
                guard let target = entry.target, !target.isEmpty, target.utf8.count <= 1024,
                      target.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }), entry.size == nil, entry.digest == nil, entry.owner_writable == nil, entry.executable == nil else { throw invalid() }
            default: throw invalid()
            }
            paths[entry.path] = entry
        }
        for entry in value.entries {
            let parent = (entry.path as NSString).deletingLastPathComponent
            guard parent.isEmpty || paths[parent]?.kind == "directory" else { throw invalid() }
            if entry.kind == "symlink" {
                let target = try value.resolve(entry.path, paths: paths, name: identity.name)
                if ["rust-toolchain-v1", "uv-python-v1"].contains(identity.recipe), target.hasPrefix("/") { throw invalid() }
                if live != nil && !SandboxedFormula.pythonInterpreter(entry) {
                    guard let member = paths[target] else { throw invalid() }
                    if member.kind == "directory" {
                        // A parent-only alias names an existing directory strictly inside this keg.
                        // The helper seals the link itself and never traverses it to publish children.
                        let parentAlias = entry.target?.components(separatedBy: "/").allSatisfy { $0 == ".." } == true
                        let root = entry.path.components(separatedBy: "/")[0].lowercased()
                        if entry.path.hasPrefix(target + "/") {
                            guard parentAlias else { throw invalid() }
                        } else {
                            guard !BottlePlan.publicRoots.contains(root) || root == "libexec" else { throw invalid() }
                        }
                    } else if member.kind != "file" { throw invalid() }
                    if ["bin", "sbin"].contains(entry.path.components(separatedBy: "/")[0].lowercased()),
                       member.executable != true { throw invalid() }
                }
            }
        }
        for path in identity.cask_binaries?.values ?? [:].values {
            guard paths[path]?.kind == "file", paths[path]?.executable == true else { throw invalid() }
            if URLComponents(string: identity.bottle_url)?.path.hasSuffix(".tar.gz") == false {
                guard paths.count == 1, paths[path]?.digest == identity.bottle_digest else { throw invalid() }
            }
        }
        if identity.recipe == "npm-global-v1" { _ = try NpmPackage.fromStoreName(identity.name).exports(value) }
        return value
    }
    // The approval binds today's catalog. The installed receipt records the catalog at publication.
    // Compare raw objects to retain unknown fields, including all file and download evidence.
    static func reusableReceipt(_ installed: Data, for approved: Data) throws -> Bool {
        if installed == approved { return true }
        func comparisonData(_ data: Data) throws -> Data? {
            guard var receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let encoded = receipt["identity"] as? String,
                  var identity = try JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any],
                  let recipe = identity["recipe"] as? String, ["full-bottle-v7", "binary-cask-v1", "homebrew-formula-v1"].contains(recipe),
                  let digest = identity.removeValue(forKey: "metadata_digest") as? String,
                  Catalog.validDigest(digest) else { return nil }
            if recipe == "homebrew-formula-v1" {
                // A tap pins the entire repository. An unrelated formula can move
                // that pin without changing this formula or any prepared files.
                let descriptor = try decode(data).descriptor()
                guard var review = identity["formula_review"] as? [String: Any],
                      let source = descriptor.formula_review?.source_url,
                      var notices = descriptor.preparation_notices, notices.count >= 2 else { return nil }
                let tag = descriptor.bottle_tag
                review["source_url"] = source.replacingOccurrences(of: "/blob/" + tag.dropFirst(7) + "/", with: "/blob/")
                identity["formula_review"] = review
                identity.removeValue(forKey: "bottle_tag")
                // SandboxedFormula.valid checks the pin and download URL in both
                // disclosure wordings. Preserve the sandbox mode and extra notices.
                notices[0] = notices[0].replacingOccurrences(of: tag, with: "commit")
                notices.remove(at: 1)
                identity["preparation_notices"] = notices
            }
            receipt["identity"] = identity
            return try JSONSerialization.data(withJSONObject: receipt, options: [.sortedKeys])
        }
        guard let existing = try comparisonData(installed) else { return false }
        return try existing == comparisonData(approved)
    }
    func descriptor() throws -> Identity { try JSONDecoder().decode(Identity.self, from: Data(identity.utf8)) }
    static func postgresqlMajor(_ name: String, version: String) -> Substring? {
        let prefix = "postgresql@"
        guard name.hasPrefix(prefix) else { return nil }
        let major = name.dropFirst(prefix.count)
        guard !major.isEmpty, major.utf8.allSatisfy({ (48...57).contains($0) }),
              version.split(separator: ".").first == major else { return nil }
        return major
    }
    func resolve(_ path: String, paths: [String: Entry], name: String) throws -> String {
        var pending = path.components(separatedBy: "/"), resolved: [String] = [], links = 0
        let prefix = "/opt/bru/pkg/\(name)/\(try directory)/"
        while !pending.isEmpty {
            let part = pending.removeFirst()
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if resolved.isEmpty {
                    guard pending.starts(with: ["..", "..", "etc"]) else { throw Self.invalid() }
                    let suffix = pending.dropFirst(3).joined(separator: "/")
                    guard Self.safePath(suffix) else { throw Self.invalid() }
                    return "/opt/bru/etc/" + suffix
                }
                resolved.removeLast(); continue
            }
            resolved.append(part)
            guard let entry = paths[resolved.joined(separator: "/")] else { throw Self.invalid() }
            if let target = entry.target {
                links += 1
                guard links <= 40 else { throw Self.invalid() }
                resolved.removeLast()
                if name == "qt", pending.isEmpty, let reference = entry.qtDependency {
                    let identity = try descriptor()
                    guard identity.recipe == "full-bottle-v7",
                          identity.dependencies.contains(where: { $0.name == reference.name }) else { throw Self.invalid() }
                    return "/opt/bru/opt/" + reference.name + "/" + reference.path
                }
                if path == "etc/clang", path == entry.path, pending.isEmpty, target == "/etc/clang",
                   name == "llvm" || name.hasPrefix("llvm@"), paths["etc.example/clang"]?.kind == "directory",
                   try descriptor().recipe == "full-bottle-v7" {
                    return target
                }
                if name == "opensearch", pending.isEmpty, path == entry.path,
                   ["plugins", "extensions"].contains(where: { path == "libexec/" + $0 && target == "/var/opensearch/" + $0 }),
                   try descriptor().recipe == "full-bottle-v7" {
                    return target
                }
                if name == "minimal-racket", pending.isEmpty, path == entry.path, let member = entry.racketOpenSSL {
                    let identity = try descriptor()
                    guard identity.recipe == "full-bottle-v7",
                          identity.dependencies.contains(where: { $0.name == "openssl@4" }) else { throw Self.invalid() }
                    return "/opt/bru/opt/openssl@4/" + member
                }
                if name == "fastlane", pending.isEmpty, path == entry.path, entry.isFastlaneNotifier {
                    let identity = try descriptor()
                    guard identity.recipe == "full-bottle-v7",
                          identity.dependencies.contains(where: { $0.name == "terminal-notifier" }) else { throw Self.invalid() }
                    return "/opt/bru/opt/terminal-notifier/terminal-notifier.app"
                }
                if pending.isEmpty, path.hasPrefix("libexec/"), let command = entry.dependencyCommand {
                    let identity = try descriptor()
                    if identity.recipe == "full-bottle-v7" {
                        guard identity.dependencies.contains(where: { $0.name == command.name }) else { throw Self.invalid() }
                        return "/opt/bru/opt/" + command.name + "/" + command.path
                    }
                }
                if pending.isEmpty, path == entry.path, let dependency = SandboxedFormula.pythonDependency(entry) {
                    let identity = try descriptor()
                    guard identity.recipe == "homebrew-formula-v1",
                          identity.dependencies.contains(where: { $0.name == dependency }),
                          identity.preparation_notices?.contains(where: { $0 == SandboxedFormula.pythonNotice || $0 == SandboxedFormula.previousPythonNotice }) == true else { throw Self.invalid() }
                    return target
                }
                if target.hasPrefix("/") {
                    if target.hasPrefix("/opt/bru/etc/") {
                        let suffix = ([String(target.dropFirst("/opt/bru/etc/".count))] + pending).joined(separator: "/")
                        guard Self.safePath(suffix) else { throw Self.invalid() }
                        return "/opt/bru/etc/" + suffix
                    }
                    guard target.hasPrefix(prefix) else { throw Self.invalid() }
                    resolved = []; pending = String(target.dropFirst(prefix.count)).components(separatedBy: "/") + pending
                } else { pending = target.components(separatedBy: "/") + pending }
            } else if !pending.isEmpty && entry.kind != "directory" { throw Self.invalid() }
        }
        return resolved.joined(separator: "/")
    }
    static func validNotice(_ notice: String) -> Bool {
        guard !notice.isEmpty, notice.utf8.count <= 2048,
              notice.unicodeScalars.allSatisfy({ $0.value == 10 || ($0.value >= 32 && $0.value != 127) }) else { return false }
        return !notice.contains("\n") || notice.components(separatedBy: "\n").allSatisfy {
            $0.isEmpty || $0.hasPrefix("$ ") || $0.hasPrefix("# ")
        }
    }

    static func validCask(_ commands: [String: String], name: String, url: String) -> Bool {
        guard !BottlePlan.managesVariantCommands(name), !PixbufCache.providers.contains(name),
              let archive = URLComponents(string: url), archive.scheme == "https",
              archive.host?.isEmpty == false, archive.user == nil, archive.password == nil,
              !commands.isEmpty, commands.count <= 128 else { return false }
        if !archive.path.hasSuffix(".tar.gz") {
            guard commands.count == 1, let source = commands.values.first,
                  !source.contains("."), !source.contains("/"), archive.path.hasSuffix("/" + source) else { return false }
        }
        return commands.allSatisfy { name, path in
            BottlePlan.validName(name) && safePath(path) && path.components(separatedBy: "/").allSatisfy(component)
        }
    }
    static func component(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 255 && !value.hasPrefix(".") && !value.contains("..") &&
        value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || "._+-@".utf8.contains($0) }
    }
    static func isInstallDirectory(_ directory: String, version: String) -> Bool {
        guard component(directory) else { return false }
        if directory == version { return true }
        guard directory.hasPrefix(version + "_"),
              let revision = Int(directory.dropFirst(version.utf8.count + 1)), revision >= 2 else { return false }
        return directory == "\(version)_\(revision)"
    }
    private static func safePath(_ path: String) -> Bool {
        !path.isEmpty && path.utf8.count <= 1024 && path.components(separatedBy: "/").first?.lowercased() != ".irnbru-receipt.json" &&
        path.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && $0.utf8.count <= 255 }
    }
    private static func invalid() -> InstallError { .message("Unsafe or unsupported prepared generation.") }
}
