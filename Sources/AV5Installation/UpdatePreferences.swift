import Foundation

public struct UpdatePreferences: Codable, Equatable, Sendable {
    public let revision: UUID
    public let automaticDefault: Bool
    public let ghOverride: Bool?
    public var ghAutomatic: Bool { ghOverride ?? automaticDefault }
    public init(automaticDefault: Bool = false, ghOverride: Bool? = nil) {
        revision = UUID(); self.automaticDefault = automaticDefault; self.ghOverride = ghOverride
    }
    public func requiresAuthentication(replacing old: Self) -> Bool {
        (!old.automaticDefault && automaticDefault) || (!old.ghAutomatic && ghAutomatic)
    }
}
public struct UpdateSnapshot: Codable, Sendable {
    public let installation: InstallationState
    public let preferences: UpdatePreferences
    public init(installation: InstallationState, preferences: UpdatePreferences) {
        self.installation = installation; self.preferences = preferences
    }
}
