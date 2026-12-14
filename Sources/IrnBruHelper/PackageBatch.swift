import Foundation
import IrnBruInstallation

/// Only an explicit failure response from the installer can split a request.
/// Connection loss, cancellation and authentication failures stop the operation.
struct PackageRequestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
func runPackageBatch(_ names: [String], isolateFailures: Bool,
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
