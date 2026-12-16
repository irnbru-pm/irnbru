import Foundation

// In-memory authority only; never decoded from IPC or persisted as a reusable grant.
public struct BottleApproval: Sendable {
    private let connection: UUID
    private let job: UUID
    private let digest: String
    private var consumed = false
    public init(review: BottleReview, connection: UUID) {
        self.connection = connection; job = review.job; digest = review.digest
    }
    public mutating func consume(job: String, digest: String, connection: UUID, connected: Bool) throws {
        let wasConsumed = consumed; consumed = true
        guard !wasConsumed, connected, self.connection == connection, self.job.uuidString == job,
              self.digest == digest else {
            throw InstallError.message("Installation approval was already used, disconnected, or belongs to another request.")
        }
    }
}

// Each worker phase starts after its own approval, if any. The helper waits
// longer to leave room for verification, publication and the XPC reply.
package enum InstallationPhase: CaseIterable {
    case resolution, preparedPackage, approvedBottles

    package static let replyTimeout: Duration = .seconds(13 * 3600)

    package var limit: Duration {
        switch self {
        case .resolution: .seconds(600)
        case .preparedPackage: .seconds(300)
        case .approvedBottles: .seconds(12 * 3600)
        }
    }

    package func check(started: ContinuousClock.Instant, connected: Bool, now: ContinuousClock.Instant = .now) throws {
        guard connected else { throw InstallError.message("Installation canceled.") }
        guard now - started < limit else {
            switch self {
            case .resolution: throw InstallError.message("Package resolution timed out after 10 minutes.")
            case .preparedPackage: throw InstallError.message("Package preparation timed out after 5 minutes.")
            case .approvedBottles: throw InstallError.message("Approved package preparation timed out after 12 hours.")
            }
        }
    }
}
