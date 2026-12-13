import Foundation
import IrnBruInstallation

/// Partial migrations operate as the user. Only the whole-prefix move needs the installer.
struct HomebrewCleanup {
    let prefix: URL
    private let fm = FileManager.default

    private func directories(_ directory: URL) throws -> [URL] {
        var info = stat()
        if lstat(directory.path, &info) != 0 {
            if errno == ENOENT { return [] }
            throw InstallError.message("Could not inspect \(directory.path).")
        }
        guard info.st_mode & S_IFMT == S_IFDIR else {
            throw InstallError.message("Unexpected entry at \(directory.path).")
        }
        return try fm.contentsOfDirectory(atPath: directory.path).filter { $0 != ".DS_Store" }.map { name in
            let url = directory.appendingPathComponent(name)
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                throw InstallError.message("Unexpected entry at \(url.path).")
            }
            return url
        }
    }

    private func dependencies(_ url: URL, cask: Bool = false) throws -> Set<String> {
        let data = try Data(contentsOf: url.appendingPathComponent("INSTALL_RECEIPT.json"))
        let receipt = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let runtime = receipt?["runtime_dependencies"]
        let entries: [[String: Any]]
        if cask, let groups = runtime as? [String: Any], groups["formula"] == nil {
            return []
        } else if let list = (cask ? (runtime as? [String: Any])?["formula"] : runtime) as? [[String: Any]] {
            entries = list
        } else {
            throw InstallError.message("Missing dependency information in \(url.path).")
        }
        return try Set(entries.map { entry in
            guard let fullName = entry["full_name"] as? String, let name = fullName.split(separator: "/").last else {
                throw InstallError.message("Unknown dependency in \(url.path).")
            }
            return String(name)
        })
    }

    func moveFormulae(_ migrated: Set<String>, trash: (URL) throws -> Void) throws -> [String] {
        let cellar = prefix.appendingPathComponent("Cellar")
        var graph: [String: Set<String>] = [:]
        for rack in try directories(cellar) {
            let versions = try directories(rack)
            guard !versions.isEmpty else { continue }
            for version in versions {
                graph[rack.lastPathComponent, default: []].formUnion(try dependencies(version))
            }
        }
        var requiredBy: [String: String] = [:]
        for cask in try directories(prefix.appendingPathComponent("Caskroom")) {
            for dependency in try dependencies(cask.appendingPathComponent(".metadata"), cask: true) {
                requiredBy[dependency] = cask.lastPathComponent
            }
        }
        let candidates = migrated.intersection(graph.keys)
        var remaining = Set(graph.keys).subtracting(candidates).union(requiredBy.keys)
        var visited = Set<String>()
        while let name = remaining.popFirst() {
            guard visited.insert(name).inserted else { continue }
            for dependency in graph[name] ?? [] {
                requiredBy[dependency] = name
                remaining.insert(dependency)
            }
        }

        var notes = candidates.intersection(requiredBy.keys).sorted().map {
            "Kept \($0) for \(requiredBy[$0]!)."
        }
        var pending = candidates.subtracting(requiredBy.keys)
        let links = try linksByFormula(in: cellar, candidates: pending)
        // Remove dependents first. If a move fails, keep its entire dependency chain.
        var moved: [String] = []
        while !pending.isEmpty {
            let needed = Set(graph.values.joined())
            let ready = pending.subtracting(needed)
            if ready.isEmpty {
                notes.append("Kept dependencies still in use: " + pending.sorted().joined(separator: ", "))
                break
            }
            for name in ready.sorted() {
                pending.remove(name)
                do {
                    try trash(cellar.appendingPathComponent(name))
                    graph.removeValue(forKey: name)
                    moved.append(name)
                } catch {
                    notes.append("Couldn’t move \(name) to Trash: \(error.localizedDescription)")
                    continue
                }
                for (link, target) in links[name] ?? [] {
                    do {
                        guard try fm.destinationOfSymbolicLink(atPath: link.path) == target else { continue }
                        if unlink(link.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                    } catch { notes.append("Couldn’t unlink \(link.path): \(error.localizedDescription)") }
                }
            }
        }
        if !moved.isEmpty { notes.insert("Moved to Trash: " + moved.sorted().joined(separator: ", "), at: 0) }
        return notes
    }

    private func linksByFormula(in cellar: URL, candidates: Set<String>) throws -> [String: [(URL, String)]] {
        var links: [String: [(URL, String)]] = [:]
        guard !candidates.isEmpty else { return links }
        let base = cellar.resolvingSymlinksInPath().path + "/"
        for path in ["bin", "sbin", "opt", "lib", "include", "share", "Frameworks", "var/homebrew/linked", "var/homebrew/pinned"] {
            let root = prefix.appendingPathComponent(path)
            guard root.resolvingSymlinksInPath().path == prefix.resolvingSymlinksInPath().path + "/" + path,
                  let entries = fm.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { continue }
            for case let link as URL in entries {
                guard try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true else { continue }
                let resolved = link.resolvingSymlinksInPath().path
                guard resolved.hasPrefix(base), let rack = resolved.dropFirst(base.count).split(separator: "/").first,
                      candidates.contains(String(rack)) else { continue }
                let target = try fm.destinationOfSymbolicLink(atPath: link.path)
                links[String(rack), default: []].append((link, target))
            }
        }
        return links
    }
}
