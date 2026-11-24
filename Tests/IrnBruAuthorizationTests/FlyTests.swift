import Foundation
import Testing
@testable import IrnBruAuthorization

@Test func flyApprovalBindsAppCommandAndOperation() throws {
    let context = try JSONDecoder().decode(FlyContext.self, from: Data(#"{"app":"work-prod"}"#.utf8))
    try context.validate(.use, arguments: ["status", "-a", "work-prod"])
    try context.validate(.save, arguments: ["auth", "import", "--app", "work-prod"])
    try context.validate(.delete, arguments: ["auth", "forget", "--app", "work-prod"])
    #expect(FlyContext.app(forKey: context.key) == "work-prod")
    #expect(throws: (any Error).self) { try context.validate(.save, arguments: ["status", "-a", "work-prod"]) }
    #expect(throws: (any Error).self) { try context.validate(.use, arguments: ["status", "-a", "other"]) }
    #expect(throws: (any Error).self) { try context.validate(.use, arguments: ["status", "-a", "work-prod", "--json"]) }
    #expect(throws: (any Error).self) { try FlyContext.validateToken("fo1_fixture") }
    try FlyContext.validateToken("FlyV1 fm2_dGVzdA==")
}
