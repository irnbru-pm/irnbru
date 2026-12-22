import Foundation
import IrnBruInstallation

/// Only an explicit failure response from the installer can split a request.
/// Connection loss, cancellation and authentication failures stop the operation.
struct PackageRequestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func runPackageBatch(_ names: [String], isolateFailures: Bool, migration: Bool = false,
                     attempt: ([String]) async throws -> Void) async throws -> [String] {
    var groups = [names], failures: [String] = []
    while let group = groups.popLast() {
        try Task.checkCancellation()
        do {
            try await attempt(group)
        } catch let outcome as PartialUpgrade {
            // The installer already activated the independent roots.
            failures.append(outcome.localizedDescription)
        } catch let failure as PackageRequestFailure where isolateFailures && !group.isEmpty {
            // A failed worker can identify the exact roots affected. Keep the
            // remaining migration together instead of bisecting it into new jobs.
            let lines = failure.message.split(separator: "\n", maxSplits: 1)
            let prefix = "Affected packages: "
            if migration, lines.count == 2, lines[0].hasPrefix(prefix) {
                let affected = Set(lines[0].dropFirst(prefix.count).components(separatedBy: ", "))
                if affected.isSubset(of: group) {
                    let reason = lines[1].prefix(while: { !$0.isNewline })
                    failures += affected.sorted().map { "Skipped \($0) — \(reason)" }
                    let remaining = group.filter { !affected.contains($0) }
                    if !remaining.isEmpty { groups.append(remaining) }
                    continue
                }
            }
            // A migration already isolates individual build failures in its worker.
            // An unattributed failure (e.g. inventory drift) must never trigger
            // speculative subdivision and new approvals.
            if migration { throw failure }
            if group.count == 1 {
                failures.append("Skipped \(group[0]) — \(failure.message)")
            } else {
                // Each smaller request resolves and obtains its own approval.
                let middle = group.count / 2
                groups.append(Array(group[middle...]))
                groups.append(Array(group[..<middle]))
            }
        }
    }
    return failures
}
