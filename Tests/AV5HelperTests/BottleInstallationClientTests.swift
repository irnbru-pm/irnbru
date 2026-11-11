import Testing
@testable import AV5Helper

@Test @MainActor func disconnectedInstallerReturnsAnErrorWithoutCrashingHelper() async {
    let client = BottleInstallationClient()
    client.close()
    await #expect(throws: (any Error).self) { try await client.inventory() }
}
