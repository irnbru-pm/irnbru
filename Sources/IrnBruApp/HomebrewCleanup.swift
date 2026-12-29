import Foundation
import IrnBruInstallation

/// Package uninstalls run as the user. Only the whole-prefix move needs the installer.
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
        var removed = Set<String>()
        var failed = false
    }

    typealias Progress = @Sendable (String) -> Void

    @concurrent static func uninstall(discovery: OnboardingDiscovery, installed: Set<String>, progress: Progress) async -> Report {
        let prefixes = discovery.brewPrefixes
        var report = Report()
        for path in prefixes.keys.sorted() {
            let current = OnboardingDiscovery.scan(prefixes: [path], paths: [])
            guard current.brewPrefixes[path] == prefixes[path] else {
                report.notes.append("Skipped uninstall because Homebrew changed at \(path).")
                report.failed = true
                continue
            }

            let cleanup = Self(prefix: URL(fileURLWithPath: path))
            do {
                let result = try cleanup.removeMigrated(installed, discovery: discovery, current: current, progress: progress)
                report.notes += result.notes
                report.removed.formUnion(result.removed)
                report.failed = report.failed || result.failed
            } catch {
                report.notes.append("Couldn’t check Homebrew dependencies at \(path). " + error.localizedDescription)
                report.failed = true
            }
        }
        return report
    }

    func removeMigrated(_ installed: Set<String>, discovery: OnboardingDiscovery, current: OnboardingDiscovery, progress: (String) -> Void = { _ in }) throws -> Report {
        let selected = current.migratedRacks(in: installed).intersection(discovery.migratedRacks(in: installed))
        let casks = discovery.selectedCasks(prefix: prefix.path, installed: installed)
        if selected.contains("hog"), discovery.postHogTapPrefixes.contains(prefix.path) != current.postHogTapPrefixes.contains(prefix.path) {
            throw InstallError.message("The PostHog tap changed during migration.")
        }
        guard !selected.isEmpty || !casks.isEmpty else { return Report() }
        guard casks.isSubset(of: current.selectedCasks(prefix: prefix.path, installed: installed)) else {
            throw InstallError.message("A selected cask changed during migration.")
        }
        return try removeFormulae(selected, indirect: current.indirectDependencies, migratedCasks: casks, progress: progress)
    }

    // Let Homebrew unlink its own files. Never force removal or implicitly remove
    // unrelated dependencies, and never invoke the privileged installer here.
    private struct BuildDependency: Error { let dependent: String }

    func brewRemove(_ name: String, cask: Bool = false) throws {
        if cask { return try removeVersion([name], cask: true) }
        let rack = prefix.appendingPathComponent("Cellar/" + name)
        var versions = Set(try directories(rack))
        while !versions.isEmpty {
            try removeVersion([name], cask: false)
            let remaining = Set(try directories(rack))
            // Homebrew may remove just the linked keg. Never loop on a pin,
            // an ambiguous result, or a newly installed version.
            guard remaining.isStrictSubset(of: versions) else {
                throw InstallError.message("Homebrew retained a version of this package.")
            }
            versions = remaining
        }
    }

    private func removeVersion(_ names: [String], cask: Bool) throws {
        let task = Process()
        task.executableURL = prefix.appendingPathComponent("bin/brew")
        task.arguments = ["rm", cask ? "--cask" : "--formula"] + names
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
        // A batch can partially succeed even when brew exits nonzero. The caller
        // checks each rack and gets individual diagnostics for survivors.
        if names.count > 1 { return }
        let name = names[0]
        // Some brew versions report a pinned formula on stderr and still exit zero.
        let retained = fm.fileExists(atPath: prefix.appendingPathComponent((cask ? "Caskroom/" : "Cellar/") + name).path)
        guard task.terminationStatus != 0 || retained else { return }
        try errors.seek(toOffset: 0)
        let lines = String(decoding: try errors.read(upToCount: 8192) ?? Data(), as: UTF8.self).split(whereSeparator: \.isNewline)
        let prefix = "because it is required to build "
        if !cask, retained, let line = lines.first(where: { $0.hasPrefix(prefix) }),
           let dependent = line.dropFirst(prefix.count).split(separator: ",").first,
           !dependent.isEmpty, dependent.count <= 256 {
            throw BuildDependency(dependent: String(dependent))
        }
        if task.terminationStatus == 0, !cask, !lines.contains(where: { $0.hasPrefix("Error:") }) { return }
        let reason = lines.first { $0.hasPrefix("because ") } ?? lines.first { $0.hasPrefix("Error:") } ?? lines.first
        let fallback = task.terminationStatus == 0 ? "Homebrew retained a version of this package." : "brew rm exited with status \(task.terminationStatus)."
        throw InstallError.message(reason.map { String($0.prefix(300)) } ?? fallback)
    }

    func removeFormulae(_ migrated: Set<String>, indirect: Set<String> = [], migratedCasks: Set<String> = [], loginShell: String? = OnboardingShell.current?.executable, progress: (String) -> Void = { _ in }) throws -> Report {
        let cellar = prefix.appendingPathComponent("Cellar")
        var graph: [String: Set<String>] = [:]
        for rack in try directories(cellar) {
            let versions = try directories(rack)
            guard !versions.isEmpty else { continue }
            for version in versions {
                graph[rack.lastPathComponent, default: []].formUnion(try dependencies(version))
            }
        }
        // Snapshot the dependency edges before brew removes the cask receipts.
        var caskDependencies: [String: Set<String>] = [:]
        for cask in try directories(prefix.appendingPathComponent("Caskroom")) {
            caskDependencies[cask.lastPathComponent] = try dependencies(cask.appendingPathComponent(".metadata"), cask: true)
        }
        var report = Report()
        var released = Set<String>()
        for token in migratedCasks.sorted() {
            guard let dependencies = caskDependencies[token] else {
                throw InstallError.message("Missing Homebrew cask receipt.")
            }
            do {
                progress("Uninstalling \(token) with Homebrew…")
                try brewRemove(token, cask: true)
                report.removed.insert(token)
                released.formUnion(dependencies)
                caskDependencies[token] = nil
            } catch {
                report.failed = true
                report.notes.append("Couldn’t uninstall \(token) from Homebrew. \(error.localizedDescription)")
            }
        }
        var requiredBy: [String: String] = [:]
        // Installing a protected shell does not change the account’s login shell.
        if let loginShell {
            let path = URL(fileURLWithPath: loginShell).resolvingSymlinksInPath().path
            let base = cellar.resolvingSymlinksInPath().path + "/"
            if path.hasPrefix(base), let rack = path.dropFirst(base.count).split(separator: "/").first {
                requiredBy[String(rack)] = "your login shell (\(loginShell))"
            }
        }
        for (token, dependencies) in caskDependencies {
            for dependency in dependencies { requiredBy[dependency] = token }
        }
        // Limit cleanup to the migrated roots and their dependency-only descendants.
        // A global brew autoremove would also remove unrelated pre-existing orphans.
        var candidates = migrated.union(released.intersection(indirect)).intersection(graph.keys)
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

        report.notes += migrated.intersection(requiredBy.keys).sorted().map {
            "Kept \($0) for \(requiredBy[$0]!)."
        }
        var pending = candidates.subtracting(requiredBy.keys)
        let total = pending.count
        // Remove dependents first. If an uninstall fails, keep its entire dependency chain.
        while !pending.isEmpty {
            let needed = Set(graph.values.joined())
            let ready = pending.subtracting(needed)
            if ready.isEmpty {
                report.notes.append("Kept dependencies still in use: " + pending.sorted().joined(separator: ", "))
                break
            }
            // Only batch independent leaves. A failed leaf must keep its entire
            // dependency tree, even if other members of this batch succeeded.
            let batch = Array(ready.sorted().prefix(32))
            let completed = total - pending.count
            let label = batch.count == 1 ? batch[0] : "\(batch.count) packages"
            progress("Homebrew cleanup (\(completed) of \(total) processed) · Uninstalling \(label)…")
            var before: [String: Set<URL>] = [:]
            if batch.count > 1 {
                for name in batch {
                    before[name] = Set(try directories(cellar.appendingPathComponent(name)))
                }
                try removeVersion(batch, cask: false)
            }
            for name in batch {
                pending.remove(name)
                do {
                    if let versions = before[name] {
                        let remaining = Set(try directories(cellar.appendingPathComponent(name)))
                        guard remaining.isSubset(of: versions) else {
                            throw InstallError.message("Homebrew versions changed during cleanup.")
                        }
                        if !remaining.isEmpty {
                            progress("Retrying \(name) with Homebrew…")
                            try brewRemove(name)
                        }
                    } else {
                        try brewRemove(name)
                    }
                    graph.removeValue(forKey: name)
                    report.removed.insert(name)
                } catch let requirement as BuildDependency {
                    // Brew knows build-only edges absent from INSTALL_RECEIPT.json.
                    let dependent = requirement.dependent.components(separatedBy: "/").last!
                    if pending.contains(dependent), graph[dependent] != nil {
                        graph[dependent]?.insert(name)
                        pending.insert(name)
                    } else {
                        report.notes.append("Kept \(name) to build \(requirement.dependent).")
                    }
                } catch {
                    report.failed = true
                    report.notes.append("Couldn’t uninstall \(name) from Homebrew. \(error.localizedDescription)")
                }
            }
        }
        return report
    }
}
