import Foundation

/// Identity and publication rules specific to third-party formulae.
package struct SandboxedFormula {
    package static func storeName(for qualified: String) -> String? {
        let store = "formula." + qualified.replacingOccurrences(of: "/", with: ".")
        guard BottlePlan.validName(store), let formula = Self(store),
              formula.source + "/" + formula.name == qualified else { return nil }
        return store
    }

    package static func qualifiedName(for store: String) -> String? {
        guard let formula = Self(store) else { return nil }
        return formula.source + "/" + formula.name
    }

    let owner: String
    let tap: String
    let name: String
    var source: String { owner + "/" + tap }
    init?(_ store: String) {
        let parts = store.split(separator: ".", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, parts[0] == "formula" else { return nil }
        let tokens = parts[3].components(separatedBy: "@")
        guard tokens.count <= 2, [parts[1], parts[2], tokens[0]].allSatisfy({ part in
            BottlePlan.validName(part) && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        if tokens.count == 2 {
            guard tokens[1].components(separatedBy: ".").allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        }
        owner = parts[1]; tap = parts[2]; name = parts[3]
    }

    static func validConflicts(_ values: [String]?, for store: String, cask: Bool) -> Bool {
        guard let values, !values.isEmpty else { return true }
        guard values.count <= 32, Set(values).count == values.count else { return false }
        if cask { return values.allSatisfy { $0 != store && BottlePlan.validName($0) } }
        return SandboxedFormula(store) != nil &&
            values.allSatisfy { SandboxedFormula("formula.owner.tap." + $0) != nil }
    }

    var completionNotice: String {
        "The formula may invoke verified archive executables in a separate offline sandbox."
    }

    package struct Disclosure: Codable, Sendable {
        package enum Sandbox: String, Codable, Sendable, CaseIterable {
            case files, buildTools, xcode
        }
        package let sandbox: Sandbox
        package let commit: String
        package let url: String
    }

    // Match the same exact declarations accepted by receipt validation. Leave
    // unfamiliar or older disclosures intact for verbatim review.
    private func sandbox(tag: String, notice: String?) -> Disclosure.Sandbox? {
        switch notice {
        case "Run \(source)/\(name) from \(tag) in a file-only sandbox.": .files
        case "Run \(source)/\(name) from \(tag) with temporary build tools in an offline sandbox.": .buildTools
        case "Run \(source)/\(name) from \(tag) with the selected Xcode in an offline sandbox.": .xcode
        default: nil
        }
    }

    private func downloadNotice(_ url: String) -> String {
        "Download \(url). Review the staged files and public destinations before publication."
    }

    static func disclosure(for name: String, tag: String, url: String, notices: inout ArraySlice<String>) -> Disclosure? {
        guard let formula = Self(name), let mode = formula.sandbox(tag: tag, notice: notices.first),
              notices.dropFirst().starts(with: [formula.downloadNotice(url), formula.completionNotice]) else { return nil }
        notices.removeFirst(3)
        return Disclosure(sandbox: mode, commit: String(tag.dropFirst(7)), url: url)
    }

    func valid(version: String, url: String, tag: String, notices: [String]) -> Bool {
        guard PreparedGeneration.component(version), version.utf8.count <= 100,
              tag.hasPrefix("commit-"), tag.utf8.count == 47,
              tag.dropFirst(7).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let address = URLComponents(string: url), address.scheme == "https", address.host?.isEmpty == false,
              address.user == nil, address.password == nil, address.port == nil, address.fragment == nil else { return false }
        let previous = "Download \(url). Publish the CLI and shell completions from this tap."
        guard let mode = sandbox(tag: tag, notice: notices.first), notices.count >= 2,
              notices[1] == downloadNotice(url) || (mode == .files && notices[1] == previous) else { return false }
        let required = Array(notices.prefix(2))
        let service = "The formula declares a service. Installation does not start it."
        // Existing generic receipts record the disclosure shown when they were approved.
        // ResolvedBottlePlan separately requires the current disclosure for each new install.
        let disclosures = [completionNotice, "For requested completions, the worker may run \(name) completion with bash, zsh or fish in a separate sandbox."]
        let variants = [required] + disclosures.flatMap { disclosure in
            [required + [disclosure], required + [disclosure, Self.pythonNotice], required + [disclosure, Self.previousPythonNotice]]
        }
        let caskNotes = ["Shell completions skipped.", "User data is preserved on removal."]
        let suffix = notices.drop(while: { !caskNotes.contains($0) })
        guard suffix.allSatisfy(caskNotes.contains) else { return false }
        let base = Array(notices.dropLast(suffix.count))
        return variants.contains { base == $0 || base == $0 + [service] }
    }

    func commandPaths(in entries: [PreparedGeneration.Entry]) -> [String] {
        entries.filter { ($0.executable == true || $0.kind == "symlink") && ($0.path.hasPrefix("bin/") || $0.path.hasPrefix("sbin/")) }.map(\.path).sorted()
    }

    static func pythonInterpreter(_ entry: PreparedGeneration.Entry) -> Bool {
        pythonDependency(entry) != nil
    }

    static func pythonDependency(_ entry: PreparedGeneration.Entry) -> String? {
        guard entry.kind == "symlink", let target = entry.target else { return nil }
        let parts = target.components(separatedBy: "/")
        guard parts.count == 7, parts.prefix(4).elementsEqual(["", "opt", "bru", "opt"]),
              parts[4].hasPrefix("python@3."), parts[5] == "bin" else { return nil }
        let minor = parts[4].dropFirst("python@3.".count)
        let exe = "python3." + minor
        guard !minor.isEmpty, minor.utf8.allSatisfy({ (48...57).contains($0) }), parts[6] == exe,
              ["libexec/bin/python", "libexec/bin/python3", "libexec/bin/" + exe].contains(entry.path) else { return nil }
        return parts[4]
    }

    static let pythonNotice = "Python builds may run the selected interpreter in an offline sandbox."
    static let previousPythonNotice = "Build the declared Python source distributions offline with the signed Python toolchain."

    // The common manifest validator checks the entire sealed tree. Extra restrictions
    // apply where a path installs a command, changes live configuration or feeds a shell.
    func valid(entries: [PreparedGeneration.Entry]) -> Bool {
        let namespace = "formula.\(owner).\(tap).\(name)"
        let commands = commandPaths(in: entries).map { ($0 as NSString).lastPathComponent }
        let completions = completionPaths(commands)
        let shellRoots = ["share/zsh", "share/fish", "share/bash-completion"]
        let completionDirs: Set<String> = ["etc", "etc/bash_completion.d", "share/zsh", "share/zsh/site-functions",
                                           "share/fish", "share/fish/vendor_completions.d", "share/bash-completion",
                                           "share/bash-completion/completions"]
        return entries.allSatisfy { entry in
            guard entry.owner_writable != true else { return false }
            let parts = entry.path.components(separatedBy: "/")
            let root = parts[0].lowercased()
            if ["bin", "sbin"].contains(root) {
                if parts.count == 1 { return entry.kind == "directory" }
                return parts.count == 2 && BottlePlan.validName(parts[1].lowercased()) &&
                    (entry.kind == "symlink" || entry.kind == "file")
            }
            let path = entry.path.lowercased()
            // Tap defaults may contain executable hooks, but may never supply
            // links or write another formula's live configuration or state.
            if entry.path == "etc/" + namespace || entry.path.hasPrefix("etc/" + namespace + "/") {
                return entry.kind == "directory" || (parts.count > 2 && entry.kind == "file")
            }
            if root == "var" {
                return entry.kind == "directory" && (entry.path == "var" || entry.path == "var/" + namespace ||
                    entry.path.hasPrefix("var/" + namespace + "/"))
            }
            if root == "etc" || root == "etc.example" || shellRoots.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
                if entry.kind == "directory" { return completionDirs.contains(entry.path) }
                return completions.contains(entry.path) && Self.validCompletion(entry)
            }
            return true
        }
    }

    private func completionPaths(_ commands: [String]) -> Set<String> {
        Set(commands.flatMap { command -> [String] in
            ["etc/bash_completion.d/" + command, "etc/bash_completion.d/" + command + ".bash", "etc/bash_completion.d/" + command + "-completion.bash",
             "share/bash-completion/completions/" + command, "share/bash-completion/completions/" + command + ".bash",
             "share/zsh/site-functions/_" + command, "share/zsh/site-functions/" + command + "-completion.zsh",
             "share/fish/vendor_completions.d/" + command + ".fish"]
        })
    }

    private static func validCompletion(_ entry: PreparedGeneration.Entry) -> Bool {
        entry.kind == "file" && entry.executable == false && (entry.size ?? Int.max) <= 8 * 1024 * 1024
    }
}

/// Captured by the network worker outside of Ruby. Query values are omitted from redirect evidence.
public struct FormulaPublication: Codable, Sendable {
    public struct Download: Codable, Sendable {
        public let urls: [String]
        public let sha256: String
    }
    public let source_url: String
    public let source: String
    public let downloads: [Download]
    public var git_revision: String? = nil
    public var ran_post_install: Bool? = nil
    public var uses_keg_alias: Bool? = nil

    func valid(for identity: PreparedGeneration.Identity) -> Bool {
        guard !source.isEmpty, source.utf8.count <= 256 * 1024,
              let link = URLComponents(string: source_url), link.scheme == "https", link.host == "github.com",
              link.port == nil, link.user == nil, link.password == nil, link.query == nil, link.fragment == nil,
              link.path.contains("/blob/" + identity.bottle_tag.dropFirst(7) + "/"), link.path.hasSuffix(".rb"),
              (1...8192).contains(downloads.count), downloads.first?.sha256 == identity.bottle_digest,
              var origin = URLComponents(string: identity.bottle_url) else { return false }
        if let git_revision {
            guard git_revision.utf8.count == 40, git_revision.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
        }
        if origin.query != nil { origin.query = "REDACTED" }
        guard downloads.first?.urls.first == origin.string else { return false }
        return downloads.allSatisfy { download in
            Catalog.validDigest(download.sha256) && (1...(git_revision == nil ? 6 : 8)).contains(download.urls.count) && download.urls.allSatisfy { raw in
                guard raw.utf8.count <= 8192, let url = URLComponents(string: raw) else { return false }
                return url.scheme == "https" && url.host?.isEmpty == false && url.user == nil && url.password == nil &&
                    url.port == nil && url.fragment == nil && (url.query == nil || url.query == "REDACTED")
            }
        }
    }

    var hosts: Set<String> {
        Set(downloads.flatMap(\.urls).compactMap { URLComponents(string: $0)?.host?.lowercased() })
    }
}
