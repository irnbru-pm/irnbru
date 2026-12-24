import Foundation
import IrnBruInstallation

/// Keep in sync with core_formula in catalog.rs. Managed dependencies have
/// their own approval and store, and are never published as Homebrew bottles.
func managedDependencies(_ packages: [String]) -> [ManagedPackage] {
    var tools: [ManagedPackage] = []
    if packages.contains(where: { $0 == "sapling" || $0 == "sugarjar" }) { tools.append(.gh) }
    if packages.contains(where: { $0 == "iamy" || $0 == "rosa-cli" }) { tools.append(.aws) }
    return tools
}

/// Only an explicit failure response from the installer can split a request.
/// Connection loss, cancellation and authentication failures stop the operation.
struct PackageRequestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func runPackageBatch(_ names: [String], batch: Bool,
                     attempt: ([String]) async throws -> Void) async throws -> [String] {
    var remaining = names, failures: [String] = []
    repeat {
        try Task.checkCancellation()
        do {
            try await attempt(remaining)
            break
        } catch let failure as PackageRequestFailure where batch {
            // Retry only explicit root failures. Unattributed errors (including
            // inventory drift) must never cause speculative jobs or approvals.
            let lines = failure.message.split(separator: "\n", maxSplits: 1)
            let prefix = "Affected packages: "
            guard lines.count == 2, lines[0].hasPrefix(prefix) else { throw failure }
            let affected = Set(lines[0].dropFirst(prefix.count).components(separatedBy: ", "))
            let details = lines[1].split(separator: "\n")
            guard affected.isSubset(of: remaining), let first = details.first else { throw failure }
            for name in remaining where affected.contains(name) {
                let reason = details.first { $0.hasPrefix(name + ": ") } ?? first
                failures.append("Skipped \(name) — \(reason)")
            }
            remaining.removeAll(where: affected.contains)
        }
    } while !remaining.isEmpty
    return failures
}

/// Counts requested packages only. Dependencies and retry attempts are not results.
struct PackageBatchResult {
    let summary: String
    let details: String

    init(upgrading: Bool, completed: Set<String>, unchanged: Set<String>, failures: [String]) {
        let changed = completed.subtracting(unchanged).sorted()
        let current = completed.intersection(unchanged).sorted()
        let action = upgrading ? "upgraded" : "installed"
        let kept = upgrading ? "already current" : "already installed"
        var counts = ["\(changed.count) \(action)"]
        var lines = failures
        if !changed.isEmpty { lines.append(action.capitalized + " " + changed.joined(separator: ", ")) }
        if !current.isEmpty {
            counts.append("\(current.count) \(kept)")
            lines.append((upgrading ? "Already current" : "Already installed") + " — " + current.joined(separator: ", "))
        }
        if !failures.isEmpty { counts.append("\(failures.count) skipped") }
        summary = counts.joined(separator: ", ")
        details = lines.joined(separator: "\n")
    }
}

struct CLIUpgradeBatch: Decodable {
    let bottles: [String]
    let tools: [ManagedPackage]

    init?(_ request: Data) {
        guard request.count <= 128 * 1024,
              let batch = try? JSONDecoder().decode(Self.self, from: request),
              batch.bottles.count + batch.tools.count > 1,
              batch.bottles.allSatisfy(BottlePlan.validName),
              Set(batch.bottles).count == batch.bottles.count,
              Set(batch.tools).count == batch.tools.count,
              batch.tools.allSatisfy({ $0.candidate != nil }) else { return nil }
        self = batch
    }
}
