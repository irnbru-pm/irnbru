import Foundation
import Testing
@testable import IrnBruApp

@Test @MainActor func unavailableInstallerReturnsAnErrorOnLaunch() async {
    let connection = LifecycleConnection("dev.mxcl.irnbru.tests.missing-" + UUID().uuidString)
    await #expect(throws: (any Error).self) { try await connection.request(.generation) }
    await connection.releaseIdle()
}
