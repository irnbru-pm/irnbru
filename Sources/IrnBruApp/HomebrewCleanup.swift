import Foundation
import IrnBruInstallation

/// Formula uninstalls run as the user. Only the whole-prefix move needs the installer.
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

    struct Report: Sendable {
        var notes: [String] = []
        var failed = false
    }

    @concurrent static func uninstall(prefixes: [String: UInt64], installed: Set<String>) async -> Report {
        var report = Report()
        for path in prefixes.keys.sorted() {
            let current = OnboardingDiscovery.scan(prefixes: [path], paths: [])
            guard current.brewPrefixes[path] == prefixes[path] else {
                report.notes.append("Skipped uninstall because Homebrew changed at \(path).")
                report.failed = true
                continue
            }
            let selected = current.migratedRacks(in: installed)
            guard !selected.isEmpty else { continue }
            let cleanup = Self(prefix: URL(fileURLWithPath: path))
            do {
                let result = try cleanup.removeFormulae(selected, indirect: current.indirectDependencies, remove: cleanup.brewRemove)
                report.notes += result.notes
                report.failed = report.failed || result.failed
            } catch {
                report.notes.append("Couldn’t check Homebrew dependencies at \(path). " + error.localizedDescription)
                report.failed = true
            }
        }
        return report
    }

    // Let Homebrew unlink its own files. Never force removal or implicitly remove
    // unrelated dependencies, and never invoke the privileged installer here.
    func brewRemove(_ name: String) throws {
        let task = Process()
        task.executableURL = prefix.appendingPathComponent("bin/brew")
        task.arguments = ["rm", "--formula", name]
        task.environment = [
            "HOME": fm.homeDirectoryForCurrentUser.path,
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_AUTOREMOVE": "1",
            "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ANALYTICS": "1"
        ]
        task.standardInput = FileHandle.nullDevice
        task.standardOutput = FileHandle.nullDevice
        guard let output = tmpfile() else { throw POSIXError(.EIO) }
        defer { fclose(output) }
        let errors = FileHandle(fileDescriptor: fileno(output), closeOnDealloc: false)
        task.standardError = errors
        try task.run()
        task.waitUntilExit()
        // Some brew versions report a pinned formula on stderr and still exit zero.
        let retained = fm.fileExists(atPath: prefix.appendingPathComponent("Cellar/" + name).path)
        guard task.terminationStatus != 0 || retained else { return }
        try errors.seek(toOffset: 0)
        let lines = String(decoding: try errors.read(upToCount: 8192) ?? Data(), as: UTF8.self).split(whereSeparator: \.isNewline)
        let reason = lines.first { $0.hasPrefix("Error:") } ?? lines.first
        let fallback = task.terminationStatus == 0 ? "Homebrew retained a version of this formula." : "brew rm exited with status \(task.terminationStatus)."
        throw InstallError.message(reason.map { String($0.prefix(300)) } ?? fallback)
    }

    func removeFormulae(_ migrated: Set<String>, indirect: Set<String> = [], remove: (String) throws -> Void) throws -> Report {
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
        // Limit cleanup to the migrated roots and their dependency-only descendants.
        // A global brew autoremove would also remove unrelated pre-existing orphans.
        var candidates = migrated.intersection(graph.keys)
        var frontier = candidates
        while let name = frontier.popFirst() {
            for dependency in graph[name] ?? [] where indirect.contains(dependency) && graph[dependency] != nil {
                if candidates.insert(dependency).inserted { frontier.insert(dependency) }
            }
        }
        // Walk back from everything staying in Homebrew, including casks.
        var remaining = Set(graph.keys).subtracting(candidates).union(requiredBy.keys)
        var visited = Set<String>()
        while let name = remaining.popFirst() {
            guard visited.insert(name).inserted else { continue }
            for dependency in graph[name] ?? [] {
                requiredBy[dependency] = name
                remaining.insert(dependency)
            }
        }

        var notes = migrated.intersection(requiredBy.keys).sorted().map {
            "Kept \($0) for \(requiredBy[$0]!)."
        }
        var pending = candidates.subtracting(requiredBy.keys)
        // Remove dependents first. If an uninstall fails, keep its entire dependency chain.
        var removed: [String] = []
        var failed = false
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
                    try remove(name)
                    graph.removeValue(forKey: name)
                    removed.append(name)
                } catch {
                    failed = true
                    notes.append("Couldn’t uninstall \(name) from Homebrew. \(error.localizedDescription)")
                }
            }
        }
        if !removed.isEmpty { notes.insert("Uninstalled with Homebrew: " + removed.sorted().joined(separator: ", "), at: 0) }
        return Report(notes: notes, failed: failed)
    }
}
