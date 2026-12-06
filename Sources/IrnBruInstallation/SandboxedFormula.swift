import Foundation

/// File-only publication with a primary command and optional prefixed companion commands.
struct SandboxedFormula {
    let owner: String
    let tap: String
    let name: String
    var source: String { owner + "/" + tap }
    init?(_ store: String) {
        let parts = store.components(separatedBy: ".")
        guard parts.count == 4, parts[0] == "formula", parts.dropFirst().allSatisfy({ part in
            BottlePlan.validName(part) && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        owner = parts[1]; tap = parts[2]; name = parts[3]
    }

    static func validConflicts(_ values: [String]?, for store: String) -> Bool {
        guard let values, !values.isEmpty else { return true }
        return SandboxedFormula(store) != nil && values.count <= 32 && Set(values).count == values.count &&
            values.allSatisfy { SandboxedFormula("formula.owner.tap." + $0) != nil }
    }

    var completionNotice: String {
        "The formula may invoke verified archive executables in a separate offline sandbox."
    }

    func valid(version: String, url: String, tag: String, notices: [String]) -> Bool {
        guard PreparedGeneration.component(version), version.utf8.count <= 100,
              tag.hasPrefix("commit-"), tag.utf8.count == 47,
              tag.dropFirst(7).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let address = URLComponents(string: url), address.scheme == "https", address.host?.isEmpty == false,
              address.user == nil, address.password == nil, address.port == nil, address.fragment == nil else { return false }
        let required = ["Run \(source)/\(name) from \(tag) in a file-only sandbox.",
                        "Download \(url). Publish the CLI and shell completions from this tap."]
        let service = "The formula declares a service. Installation does not start it."
        // Existing generic receipts record the disclosure shown when they were approved.
        // ResolvedBottlePlan separately requires the current disclosure for each new install.
        let disclosures = [completionNotice, "For requested completions, the worker may run \(name) completion with bash, zsh or fish in a separate sandbox."]
        let variants = [required] + disclosures.flatMap { disclosure in
            [required + [disclosure], required + [disclosure, Self.pythonNotice]]
        }
        return variants.contains { notices == $0 || notices == $0 + [service] }
    }

    func commands(in entries: [PreparedGeneration.Entry]) -> [String] {
        entries.filter { ($0.kind == "file" || $0.kind == "symlink") && $0.path.hasPrefix("bin/") }.map { String($0.path.dropFirst(4)) }.sorted()
    }

    static func pythonInterpreter(_ entry: PreparedGeneration.Entry) -> Bool {
        ["libexec/bin/python", "libexec/bin/python3", "libexec/bin/python3.13"].contains(entry.path)
            && entry.kind == "symlink" && entry.target == "/opt/bru/opt/python@3.13/bin/python3.13"
    }

    static let pythonNotice = "Build the declared Python source distributions offline with the signed Python toolchain."

    func valid(entries: [PreparedGeneration.Entry], python: Bool = false) -> Bool {
        if entries.contains(where: { $0.path == "libexec" || $0.path.hasPrefix("libexec/") }) {
            return validPrivateTree(entries, python: python)
        }
        let aliases = entries.filter { $0.kind == "symlink" }
        let commands = commands(in: entries.filter { $0.kind != "symlink" })
        guard !commands.isEmpty, commands.count + aliases.count <= 16, commands.allSatisfy(BottlePlan.validName) else { return false }
        let binaries = Set(commands.map { "bin/" + $0 })
        let completions = completionPaths(commands)
        return entries.allSatisfy { entry in
            guard entry.owner_writable != true else { return false }
            switch entry.kind {
            case "symlink":
                return entry.path.hasPrefix("bin/") && BottlePlan.validName(String(entry.path.dropFirst(4))) &&
                    entry.target.map(commands.contains) == true
            case "directory":
                return entry.path == "bin" || completions.contains { $0.hasPrefix(entry.path + "/") }
            case "file":
                if binaries.contains(entry.path) { return entry.executable == true }
                if completions.contains(entry.path) { return Self.validCompletion(entry) }
                return PreparedGeneration.component(entry.path) && entry.executable == false
            default: return false
            }
        }
    }

    private func completionPaths(_ commands: [String]) -> Set<String> {
        Set(commands.flatMap { command -> [String] in
            ["etc/bash_completion.d/" + command, "etc/bash_completion.d/" + command + "-completion.bash",
             "share/zsh/site-functions/_" + command, "share/zsh/site-functions/" + command + "-completion.zsh",
             "share/fish/vendor_completions.d/" + command + ".fish"]
        })
    }

    private static func validCompletion(_ entry: PreparedGeneration.Entry) -> Bool {
        entry.kind == "file" && entry.executable == false && (entry.size ?? Int.max) <= 8 * 1024 * 1024
    }

    private func validPrivateTree(_ entries: [PreparedGeneration.Entry], python: Bool) -> Bool {
        let commands = commands(in: entries)
        guard (1...16).contains(commands.count), entries.count <= 512,
              commands.allSatisfy(BottlePlan.validName) else { return false }
        let executables = Set(entries.filter { $0.kind == "file" && $0.executable == true }.map(\.path))
        let completions = completionPaths(commands)
        let completionDirs = ["etc", "etc/bash_completion.d", "share", "share/zsh", "share/zsh/site-functions",
                              "share/fish", "share/fish/vendor_completions.d"]
        return entries.allSatisfy { entry in
            guard entry.owner_writable != true else { return false }
            let parts = entry.path.components(separatedBy: "/")
            if python && Self.pythonInterpreter(entry) { return true }
            if completions.contains(entry.path) { return Self.validCompletion(entry) }
            if parts.first == "libexec" {
                return parts.count <= 9 && parts.allSatisfy { PreparedGeneration.component($0.replacingOccurrences(of: " ", with: "_")) } &&
                    (entry.kind == "directory" || (parts.count > 1 && entry.kind == "file"))
            }
            if entry.kind == "directory" { return entry.path == "bin" || completionDirs.contains(entry.path) }
            guard parts.count == 2, parts[0] == "bin" else { return false }
            let target = (python ? "libexec/bin/" : "libexec/") + parts[1]
            if entry.kind == "symlink" { return executables.contains(target) && entry.target == "../" + target }
            guard entry.kind == "file", entry.executable == true else { return false }
            return executables.contains { member in
                guard member.hasPrefix("libexec/"), member.split(separator: "/").last.map(String.init) == parts[1] else { return false }
                let launcher = "#!/bin/bash\nexec \"/opt/bru/opt/formula.\(owner).\(tap).\(name)/\(member)\" \"$@\"\n"
                return entry.digest == TreeManifest.hash(Data(launcher.utf8))
            }
        }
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

    func valid(for identity: PreparedGeneration.Identity) -> Bool {
        guard !source.isEmpty, source.utf8.count <= 256 * 1024,
              let link = URLComponents(string: source_url), link.scheme == "https", link.host == "github.com",
              link.port == nil, link.user == nil, link.password == nil, link.query == nil, link.fragment == nil,
              link.path.contains("/blob/" + identity.bottle_tag.dropFirst(7) + "/"), link.path.hasSuffix(".rb"),
              (1...17).contains(downloads.count), downloads.first?.sha256 == identity.bottle_digest,
              var origin = URLComponents(string: identity.bottle_url) else { return false }
        if origin.query != nil { origin.query = "REDACTED" }
        guard downloads.first?.urls.first == origin.string else { return false }
        return downloads.allSatisfy { download in
            Catalog.validDigest(download.sha256) && (1...6).contains(download.urls.count) && download.urls.allSatisfy { raw in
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
