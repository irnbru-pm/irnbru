import Foundation

public enum CredentialOperation: String, Codable, Sendable { case use, save, delete }

public struct CredentialRequest: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let operation: CredentialOperation
    public let key: String
    public let credentialRevision: UUID?
    public let evidence: ExecutionEvidence
    public let classification: SecretGateRequestClassification
    public let proposedValue: String?

    public init(operation: CredentialOperation, key: String, credentialRevision: UUID?, evidence: ExecutionEvidence, proposedValue: String? = nil) throws {
        guard key.hasPrefix("GH_TOKEN_"), key.count <= 512,
              key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 }),
              (operation == .save) == (proposedValue != nil),
              proposedValue.map({ !$0.isEmpty && $0.utf8.count <= 64 * 1024 && !$0.contains("\0") }) ?? true else {
            throw AuthorizationFailure("Invalid GitHub credential request.")
        }
        id = UUID(); self.operation = operation; self.key = key
        self.credentialRevision = credentialRevision; self.evidence = evidence
        self.proposedValue = proposedValue
        classification = operation == .use ? ghRequestClassification(evidence.arguments) : .unknown
    }
}

public enum ApprovalAction: String, Codable, Sendable { case allow, deny, allowTenMinutes, denyTwoMinutes, configureAndAllow }

// All callers use one ledger on the authorization actor. Taking a request consumes
// the decision slot before authentication or fulfillment can suspend execution.
public struct RequestLedger: Sendable {
    private struct Entry: Sendable { let request: CredentialRequest; let deadline: ContinuousClock.Instant }
    private var entries: [UUID: Entry] = [:]
    public init() {}
    public mutating func insert(_ request: CredentialRequest, now: ContinuousClock.Instant = .now) throws {
        guard entries.count < 64, entries[request.id] == nil else { throw AuthorizationFailure("Too many pending requests.") }
        entries[request.id] = Entry(request: request, deadline: now.advanced(by: .seconds(300)))
    }
    public mutating func take(_ id: UUID, now: ContinuousClock.Instant = .now) throws -> CredentialRequest {
        guard let entry = entries.removeValue(forKey: id), now < entry.deadline else {
            throw AuthorizationFailure("The approval request expired or was already resolved.")
        }
        return entry.request
    }
    public mutating func cancel(_ id: UUID) { entries.removeValue(forKey: id) }
    public var requests: [CredentialRequest] { entries.values.map(\.request) }
}
