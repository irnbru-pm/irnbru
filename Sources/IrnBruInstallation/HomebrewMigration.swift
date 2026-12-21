import Foundation

package enum HomebrewMigration {
    // Keg-only tools need not have links in the prefix. Ignore libraries,
    // private helpers and directories that happen to have the search bit set.
    package static func hasCommand(in keg: URL) -> Bool {
        let fm = FileManager.default
        return ["bin", "sbin"].contains { directory in
            let entries = (try? fm.contentsOfDirectory(at: keg.appendingPathComponent(directory),
                                                       includingPropertiesForKeys: nil)) ?? []
            return entries.contains { entry in
                let target = entry.resolvingSymlinksInPath()
                return fm.isExecutableFile(atPath: target.path)
                    && (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            }
        }
    }

    // A dependency can also be a command the user runs directly, e.g. python3.14.
    // Only count executable links into this prefix’s Cellar.
    package static func linkedCommands(in prefix: String) -> [String: Set<String>] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: prefix)
        let cellar = root.appendingPathComponent("Cellar").resolvingSymlinksInPath().path + "/"
        var racks: [String: Set<String>] = [:]
        for directory in ["bin", "sbin"] {
            let links = (try? fm.contentsOfDirectory(at: root.appendingPathComponent(directory),
                                                      includingPropertiesForKeys: [.isSymbolicLinkKey])) ?? []
            for link in links where (try? link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                let target = link.resolvingSymlinksInPath()
                guard target.path.hasPrefix(cellar), fm.isExecutableFile(atPath: target.path),
                      (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
                      let rack = target.path.dropFirst(cellar.count).split(separator: "/").first else { continue }
                racks[String(rack), default: []].insert(directory + "/" + link.lastPathComponent)
            }
        }
        return racks
    }
}
