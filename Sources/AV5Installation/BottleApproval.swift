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
