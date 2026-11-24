import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func flySessionAndLegacyRemoval() throws {
    let context = try JSONDecoder().decode(FlyContext.self, from: Data(#"{"command":"flyctl auth logout"}"#.utf8))
    #expect(context.key == "FLY_ACCESS_TOKEN")
    try context.validate(.use, arguments: ["deploy", "--app", "example"])
    try context.validate(.save, arguments: ["auth", "login"])
    try context.validate(.delete, arguments: ["auth", "logout"])
    #expect(throws: (any Error).self) { try FlyContext(app: nil, command: "flyctl deploy").validate(.delete, arguments: ["deploy"]) }
    #expect(context.classify(["apps", "list"]) == .readOnly)
    #expect(context.classify(["status", "-a", "example"]) == .readOnly)
    #expect(context.classify(["status", "-a", "example", "--debug"]) == .unknown)
    #expect(context.classify(["deploy"]) == .unknown)
    #expect(FlyContext(app: nil, command: "flyctl auth token").classify(["auth", "token"]) == .secretDump)
    #expect(FlyContext(app: nil, command: "flyctl deploy").classify(["deploy"]) == .mutating)
    try FlyContext.validateToken("fo1_fixture,fm2_dGVzdA==")
    #expect(throws: (any Error).self) { try FlyContext.validateToken("token\n") }

    let legacy = try JSONDecoder().decode(FlyContext.self, from: Data(#"{"app":"work-prod"}"#.utf8))
    try legacy.validate(.delete, arguments: ["auth", "forget", "-a", "work-prod"])
    #expect(throws: (any Error).self) { try legacy.validate(.use, arguments: ["status", "-a", "work-prod"]) }
}
