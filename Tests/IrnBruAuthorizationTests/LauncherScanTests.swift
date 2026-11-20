import Foundation
import Testing
@testable import IrnBruAuthorization

// Set these to exercise the real macOS seal and live-code checks against a running nested helper.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_LAUNCHER_APP"] != nil))
func selectedNestedExecutableRepresentsItsSignedParent() async throws {
    let env = ProcessInfo.processInfo.environment
    let path = try #require(env["IRNBRU_TEST_LAUNCHER_APP"])
    let pid = try #require(env["IRNBRU_TEST_HELPER_PID"].flatMap(Int32.init))
    let execution = try ProcessExecution.capture(pid)
    let scan = try await LauncherScan.inspect(URL(fileURLWithPath: path))
    let relative = String(execution.path.dropFirst(path.count + 1))
    let helper = try #require(scan.preferences.helpers[relative])
    var settings = LauncherSettings()
    let independent = try verifiedLaunchers(execution, settings: settings)
    #expect(!independent.contains { $0.requirement == scan.requirement })
    var selected = scan.preferences
    selected.helpers = [relative: helper]
    settings.launchers[scan.requirement] = selected
    let associated = try verifiedLaunchers(execution, settings: settings)
    #expect(associated.first?.requirement == scan.requirement)
    settings.launchers[scan.requirement]?.helpers = [relative: "different signing identity"]
    #expect(try verifiedLaunchers(execution, settings: settings) == independent)
}
