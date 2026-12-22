import Foundation

extension ResolvedBottlePlan {
    // Conflicts refer to providers or consumers. Only requested roots can be skipped.
    // Follow the approved edges even when a dependency is itself a requested root.
    func affected(_ roots: [String], by packages: Set<String>) -> [String] {
        var consumers: [String: [String]] = [:]
        for package in self.packages {
            for dep in package.dependencies { consumers[dep, default: []].append(package.name) }
        }
        var blocked = packages, pending = Array(packages)
        while let name = pending.popLast() {
            for consumer in consumers[name] ?? [] where blocked.insert(consumer).inserted { pending.append(consumer) }
        }
        return roots.filter(blocked.contains)
    }

    package func initialReview(requested: String, upgrading: Bool, batch: Bool, job: UUID,
                               inventory: Data, preflight: () throws -> Void) throws -> BottleReview {
        do {
            try preflight()
            return try review(requested: requested, upgrading: upgrading, job: job, inventory: inventory)
        } catch InstallError.conflict(let names, let reason) where batch {
            let roots = affected(try BottlePlan.requestedNames(requested), by: names)
            guard !roots.isEmpty else { throw BottlePlan.invalid() }
            throw InstallError.message("Affected packages: " + roots.joined(separator: ", ") + "\n" + reason)
        }
    }

    // Work exclusively from this job's receipts. A local conflict never causes a
    // second download, resolution or publication of an unreviewed dependency.
    package func preparedReview(requested: String, upgrading: Bool, batch: Bool,
                                manifests: [String: Data], skipped: [String: String], hooks: Set<String>, skipRunning: Bool = false,
                                review: (BottlePlan) throws -> BottleReview) throws -> (BottlePlan, BottleReview) {
        let initialFailures = skipped.count
        var skipped = skipped
        let dependencies = Dictionary(uniqueKeysWithValues: packages.map { ($0.name, $0.dependencies) })
        while true {
            let request = try BottlePlan.survivingRequest(requested, skipped: skipped, batch: batch)
            let roots = try BottlePlan.requestedNames(request)
            var pending = roots, needed = Set<String>()
            while let name = pending.popLast() {
                guard let deps = dependencies[name], skipped[name] == nil else { throw BottlePlan.invalid() }
                if needed.insert(name).inserted { pending += deps }
            }
            // The worker must supply exactly its reported closure. Only the
            // installer may narrow it further in response to local conflicts.
            if skipped.count == initialFailures, Set(manifests.keys) != needed { throw BottlePlan.invalid() }
            do {
                let receipts = try needed.sorted().map { name in
                    guard let receipt = manifests[name] else { throw BottlePlan.invalid() }
                    return receipt
                }
                let plan = try BottlePlan(requested: request, manifests: receipts, upgrading: upgrading)
                try validate(plan, selectedHooks: hooks, skipped: Set(skipped.keys))
                var result = try review(plan)
                if batch, upgrading, skipRunning, let running = result.running, !running.isEmpty {
                    throw InstallError.conflict(Set(running), "Running packages: " + running.joined(separator: ", ") + ". Retry with bru upgrade --allow-running.")
                }
                if !skipped.isEmpty { result.skippedPackages = skipped }
                return (plan, result)
            } catch InstallError.conflict(let names, let reason) where batch {
                let blocked = affected(roots, by: names)
                guard !blocked.isEmpty else { throw BottlePlan.invalid() }
                let forbidden = CharacterSet.controlCharacters.union(.newlines)
                let message = String(String.UnicodeScalarView(reason.unicodeScalars.filter { !forbidden.contains($0) }.prefix(240)))
                for root in blocked { skipped[root] = message }
                if blocked.count == roots.count {
                    let original = try BottlePlan.requestedNames(requested)
                    throw PartialInstallation(succeeded: [], failures: original.map { "Skipped \($0) — \(skipped[$0]!)" }, upgrading: upgrading)
                }
            }
        }
    }
}
