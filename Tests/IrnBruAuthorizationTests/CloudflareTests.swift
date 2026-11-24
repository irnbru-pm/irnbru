import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func cloudflareContextRequiresMatchingCommandAndProfile() throws {
    func context(_ profile: String) throws -> CloudflareContext {
        let data = try JSONEncoder().encode(["operation":"zones list", "account":"", "zone":"", "profile":profile])
        return try JSONDecoder().decode(CloudflareContext.self, from: data)
    }
    let work = try context("Work")
    try work.validate(arguments: ["zones", "list", "--profile", "Work"])
    #expect(CloudflareContext.profile(forKey: work.key) == "Work")
    #expect(work.key != (try context("work")).key)
    #expect(throws: (any Error).self) { try work.validate(arguments: ["zones", "delete"]) }
    #expect(throws: (any Error).self) { try context("../escape").validate(arguments: ["zones", "list"]) }
    try CloudflareContext.validateCredential(#"{"oauth_token":"fixture","expiration_time":"2030-01-01T00:00:00.000Z","scopes":["zone:read"]}"#)
    #expect(throws: (any Error).self) { try CloudflareContext.validateCredential(#"{"api_token":"fixture"}"#) }
    #expect(GatePolicyRegions.levels(for: .cf) == GatePolicyRegions.levels(for: .aws))
}
