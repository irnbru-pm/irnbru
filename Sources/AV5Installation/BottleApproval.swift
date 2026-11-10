import Foundation

// In-memory authority only; never decoded from IPC or persisted as a reusable grant.
public struct BottleApproval: Sendable {
    private let connection: UUID
    private let job: UUID
    private let digest: String
    private let deadline: ContinuousClock.Instant
    private var consumed = false
    public init(review: BottleReview, connection: UUID, now: ContinuousClock.Instant = .now) {
        self.connection = connection; job = review.job; digest = review.digest
        deadline = now.advanced(by: .seconds(300))
    }
    public mutating func consume(job: String, digest: String, connection: UUID, connected: Bool,
                                 now: ContinuousClock.Instant = .now) throws {
        let wasConsumed = consumed; consumed = true
        guard !wasConsumed, connected, self.connection == connection, self.job.uuidString == job,
              self.digest == digest, now < deadline else {
            throw InstallError.message("Installation approval expired, was already used, or belongs to another request.")
        }
    }
}
