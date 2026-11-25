import Foundation
import Testing
import IrnBruAuthorization
@testable import IrnBruHelper

@Test func gitSSHGlobalToggleRestoresPreviousCommand() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    func git(_ args: [String], in directory: URL) throws -> String {
        let git = Process()
        git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        git.currentDirectoryURL = directory
        git.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1"]
        git.arguments = args
        let output = Pipe()
        git.standardOutput = output
        try git.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        git.waitUntilExit()
        #expect(git.terminationStatus == 0)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
    _ = try git(["config", "--global", "core.sshCommand", "/custom/ssh"], in: home)
    _ = try git(["init", "-q", "existing"], in: home)
    try GitSSHConfiguration.update(enabled: true, home: home.path) {}
    try GitSSHConfiguration.update(enabled: true, home: home.path) {}
    _ = try git(["init", "-q", "new"], in: home)
    for directory in ["existing", "new"] {
        #expect(try git(["config", "--get", "core.sshCommand"], in: home.appendingPathComponent(directory)) == GitSSHOperation.sshCommand)
    }
    #expect(throws: AuthorizationFailure.self) {
        try GitSSHConfiguration.update(enabled: false, home: home.path) { throw AuthorizationFailure("fixture") }
    }
    #expect(try git(["config", "--global", "--get-all", "core.sshCommand"], in: home) == "/custom/ssh\n" + GitSSHOperation.sshCommand)
    try GitSSHConfiguration.update(enabled: false, home: home.path) {}
    #expect(try git(["config", "--global", "--get-all", "core.sshCommand"], in: home) == "/custom/ssh")
}
