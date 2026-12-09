import Foundation
import Testing
@testable import IrnBruApp

@MainActor
@Test func updateChannelsRequireTheExpectedReleaseProtection() throws {
    typealias Status = AppUpdates.ReleaseStatus
    let stable = Status(immutable: true, prerelease: false)
    let rehearsal = Status(immutable: false, prerelease: true)
    let mutableStable = Status(immutable: false, prerelease: false)
    let missing = try JSONDecoder().decode(Status.self, from: Data(#"{"prerelease":true}"#.utf8))

    #expect(stable.allowsUpdate(rehearsal: false))
    #expect(!stable.allowsUpdate(rehearsal: true))
    #expect(rehearsal.allowsUpdate(rehearsal: true))
    #expect(!rehearsal.allowsUpdate(rehearsal: false))
    #expect(!mutableStable.allowsUpdate(rehearsal: false))
    #expect(!missing.allowsUpdate(rehearsal: true))
}
