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

// The fixture is a signed bundled ripgrep. Its copy waits on stdin without touching user files.
@Test(.enabled(if: ProcessInfo.processInfo.environment["IRNBRU_TEST_RG_APP"] != nil))
func outsideHelperRequiresSelectedSignerAndInstalledParent() async throws {
    let path = try #require(ProcessInfo.processInfo.environment["IRNBRU_TEST_RG_APP"])
    let root = URL(fileURLWithPath: path)
    let relative = "Contents/Resources/rg"
    let scan = try await LauncherScan.inspect(root)
    let helper = try #require(scan.preferences.helpers[relative])
    let signer = try #require(scan.preferences.helperSigners?[relative])
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let copy = folder.appendingPathComponent("rg")
    try FileManager.default.copyItem(at: root.appendingPathComponent(relative), to: copy)
    let process = Process()
    process.executableURL = copy; process.arguments = ["pattern", "-"]
    let input = Pipe(); process.standardInput = input
    try process.run()
    defer { try? input.fileHandleForWriting.close(); process.waitUntilExit() }
    let execution = try ProcessExecution.capture(process.processIdentifier)
    var settings = LauncherSettings()
    var prefs = scan.preferences
    prefs.helpers = [relative: helper]; prefs.helperSigners = [relative: signer]
    func representsParent() throws -> Bool {
        settings.launchers = [scan.requirement: prefs]
        return try verifiedLaunchers(execution, settings: settings).first?.requirement == scan.requirement
    }
    #expect(try !representsParent())
    prefs.allowOutsideBundle = true
    #expect(try representsParent())
    prefs.parentSigner?.identifier = "wrong"
    #expect(try !representsParent())
    prefs.parentSigner = scan.preferences.parentSigner
    prefs.helperSigners?[relative]?.team = "wrong"
    #expect(try !representsParent())
    prefs.helperSigners?[relative] = signer
    prefs.helpers.removeAll()
    #expect(try !representsParent())
    prefs.helpers[relative] = helper
    prefs.path = folder.appendingPathComponent("Missing.app").path
    #expect(try !representsParent())
}
