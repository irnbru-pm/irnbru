import Foundation
import Synchronization

public struct RequesterDisconnected: LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? { "The requester disconnected." }
}

public final class RequestCancellation: Sendable {
    private let canceled = Mutex(false)
    public init() {}
    public func cancel() { canceled.withLock { $0 = true } }
    public func validate() throws {
        guard !canceled.withLock({ $0 }) else { throw RequesterDisconnected() }
    }
}

public enum AuthorizationTransaction {
    // No suspension point is permitted between final validation, policy commit,
    // and fulfillment. The helper's actor serializes all credential/policy mutations.
    public static func fulfill<Result>(
        request: CredentialRequest,
        cancellation: RequestCancellation,
        expectedPolicyRevision: UUID,
        currentPolicyRevision: () throws -> UUID,
        currentCredentialRevision: () throws -> UUID?,
        validateExecution: () throws -> Void,
        persistReviewedPolicy: (() throws -> Void)? = nil,
        perform: () throws -> Result
    ) throws -> Result {
        try cancellation.validate()
        try validateExecution()
        guard try currentPolicyRevision() == expectedPolicyRevision,
              try currentCredentialRevision() == request.credentialRevision else {
            throw AuthorizationFailure("The credential or gate changed during approval.")
        }
        try cancellation.validate()
        try persistReviewedPolicy?()
        return try perform()
    }
}
