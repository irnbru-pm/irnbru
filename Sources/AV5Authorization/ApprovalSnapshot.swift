import Foundation

public struct ApprovalSummary: Codable, Identifiable, Sendable {
    public let id: UUID
    public let title: String
    public let credential: String
    public let launcher: String
    public let classification: String
    public let details: String
    public let canGrantTenMinutes: Bool
    public let canDenyTwoMinutes: Bool
    public init(id: UUID, title: String, credential: String, launcher: String, classification: String, details: String, canGrantTenMinutes: Bool, canDenyTwoMinutes: Bool) {
        self.id = id; self.title = title; self.credential = credential; self.launcher = launcher
        self.classification = classification; self.details = details
        self.canGrantTenMinutes = canGrantTenMinutes; self.canDenyTwoMinutes = canDenyTwoMinutes
    }
}
public struct ApprovalSnapshot: Codable, Sendable {
    public let requests: [ApprovalSummary]
    public let credentials: [String]
    public let policy: GateConfiguration
    public let error: String?
    public init(requests: [ApprovalSummary], credentials: [String], policy: GateConfiguration, error: String?) {
        self.requests = requests; self.credentials = credentials; self.policy = policy; self.error = error
    }
}
