import Foundation
import IrnBruInstallation

/// Only an explicit failure response from the installer can split a request.
/// Connection loss, cancellation and authentication failures stop the operation.
struct PackageRequestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func runPackageBatch(_ names: [String], isolateFailures: Bool, batchInstall: Bool = false,
                     attempt: ([String]) async throws -> Void) async throws -> [String] {
    var groups = [names], failures: [String] = []
    while let group = groups.popLast() {
        try Task.checkCancellation()
        do {
            try await attempt(group)
        } catch let failure as PackageRequestFailure where isolateFailures && !group.isEmpty {
            // A failed worker can identify the exact roots affected. Keep the
            // remaining packages together instead of bisecting it into new jobs.
            let lines = failure.message.split(separator: "\n", maxSplits: 1)
            let prefix = "Affected packages: "
            if batchInstall, lines.count == 2, lines[0].hasPrefix(prefix) {
                let affected = Set(lines[0].dropFirst(prefix.count).components(separatedBy: ", "))
                if affected.isSubset(of: group) {
                    let details = lines[1].split(separator: "\n")
                    guard let first = details.first else { throw failure }
                    for name in group where affected.contains(name) {
                        let reason = details.first { $0.hasPrefix(name + ": ") } ?? first
                        failures.append("Skipped \(name) — \(reason)")
                    }
                    let remaining = group.filter { !affected.contains($0) }
                    if !remaining.isEmpty { groups.append(remaining) }
                    continue
                }
            }
            // A batch install already isolates individual build failures in its worker.
            // An unattributed failure (e.g. inventory drift) must never trigger
            // speculative subdivision and new approvals.
            if batchInstall { throw failure }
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
