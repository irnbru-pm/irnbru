import Foundation
import IrnBruInstallation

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
