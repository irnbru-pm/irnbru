import Foundation

// Display information only. Publication always prepares and validates a fresh plan.
public struct PackageSnapshot: Codable, Sendable {
    public var inventory: Data?
    public var tools: [String: Data] = [:]
    public var updates: Data?
    public var checkedAt: Date?
    public var errors: [String: String] = [:]
    public var refreshing = false
    public init() {}
}
