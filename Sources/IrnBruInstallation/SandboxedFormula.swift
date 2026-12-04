import Foundation

/// The first live-formula profile publishes one same-named CLI and its shell completions.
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

    func valid(version: String, url: String, tag: String, notices: [String]) -> Bool {
        guard PreparedGeneration.component(version), version.utf8.count <= 100,
              tag.hasPrefix("commit-"), tag.utf8.count == 47,
              tag.dropFirst(7).utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let address = URLComponents(string: url), address.scheme == "https", address.host?.isEmpty == false,
              address.user == nil, address.password == nil, address.port == nil, address.fragment == nil,
              (address.path.hasSuffix(".zip") || address.path.hasSuffix(".tar.gz")) else { return false }
        let required = ["Run \(source)/\(name) from \(tag) in a file-only sandbox.",
                        "Download \(url). Publish the CLI and shell completions from this tap."]
        return notices == required || notices == required + ["The formula declares a service. Installation does not start it."]
    }

    func valid(entries: [PreparedGeneration.Entry]) -> Bool {
        let binary = "bin/" + name
        let paths = [binary, "etc/bash_completion.d/" + name, "share/zsh/site-functions/_" + name,
                     "share/fish/vendor_completions.d/" + name + ".fish"]
        return entries.contains { $0.path == binary && $0.kind == "file" && $0.executable == true } &&
            entries.allSatisfy { entry in
                guard entry.owner_writable != true else { return false }
                if entry.kind == "directory" { return paths.contains { $0.hasPrefix(entry.path + "/") } }
                return entry.kind == "file" && paths.contains(entry.path) &&
                    (entry.path == binary || (entry.executable == false && (entry.size ?? Int.max) <= 2 * 1024 * 1024))
            }
    }
}
