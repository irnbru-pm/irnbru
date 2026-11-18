import Foundation
import Darwin
import Testing
import IrnBruAuthorization
@testable import IrnBruHelper

@Test func sshRoutingPreservesScopesAndIsReversible() throws {
    let original = Data("# My settings\nHost private\n  IdentityAgent /another/agent\n  User me\nMatch host special\n  Port 2222".utf8)
    let enabled = try SSHClientConfiguration.contents(original, enabled: true)
    #expect(enabled == SSHClientConfiguration.block + original)
    #expect(try SSHClientConfiguration.contents(enabled, enabled: true) == enabled)
    #expect(try SSHClientConfiguration.contents(enabled, enabled: false) == original)
    #expect(throws: (any Error).self) { try SSHClientConfiguration.contents(original + SSHClientConfiguration.block, enabled: true) }
    #expect(throws: (any Error).self) { try SSHClientConfiguration.contents(Data("# BEGIN IrnBru SSH Agent\nchanged".utf8), enabled: false) }
}

@Test func sshRoutingWritesBackupAndRollsBackFailedSettingsSave() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("config")
    let original = Data("Host example\n  User fixture\n".utf8)
    try original.write(to: config)
    var committed = false
    try SSHClientConfiguration.update(enabled: true, directory: root.path) { committed = true }
    #expect(committed)
    #expect(try Data(contentsOf: config) == SSHClientConfiguration.block + original)
    let backups = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".config.irnbru-backup.") }
    #expect(backups.count == 1)
    #expect(try Data(contentsOf: backups[0]) == original)
    #expect(throws: (any Error).self) {
        try SSHClientConfiguration.update(enabled: false, directory: root.path) { throw AuthorizationFailure("fixture") }
    }
    #expect(try Data(contentsOf: config) == SSHClientConfiguration.block + original)
    try SSHClientConfiguration.update(enabled: false, directory: root.path) {}
    #expect(try Data(contentsOf: config) == original)
    try FileManager.default.removeItem(at: config)
    #expect(throws: (any Error).self) {
        try SSHClientConfiguration.update(enabled: true, directory: root.path) { throw AuthorizationFailure("fixture") }
    }
    #expect(!FileManager.default.fileExists(atPath: config.path))
    try FileManager.default.createSymbolicLink(atPath: config.path, withDestinationPath: backups[0].path)
    #expect(throws: (any Error).self) { try SSHClientConfiguration.update(enabled: true, directory: root.path) {} }
    #expect(try Data(contentsOf: backups[0]) == original)
}

@Test func sshUsesManagedAgentWithoutChangingHostOptions() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("config")
    try Data("Host fixture\n  IdentityAgent /old/socket\n  User fixture-user\n  Port 2222\n".utf8).write(to: config)
    try SSHClientConfiguration.update(enabled: true, directory: root.path) {}
    let process = Process(), output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    process.arguments = ["-G", "-F", config.path, "fixture"]
    process.standardOutput = output; process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
    let settings = String(decoding: data, as: UTF8.self)
    #expect(process.terminationStatus == 0)
    #expect(settings.contains("identityagent \(NSHomeDirectory())/.local/share/irnbru/ssh-agent.sock\n"))
    #expect(settings.contains("user fixture-user\n"))
    #expect(settings.contains("port 2222\n"))
}

@Test func sshRoutingDoesNotOverwriteAnInterveningEditDuringRollback() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let config = root.appendingPathComponent("config")
    let edited = Data("# edited while saving\n".utf8)
    #expect(throws: (any Error).self) {
        try SSHClientConfiguration.update(enabled: true, directory: root.path) {
            try edited.write(to: config)
            throw AuthorizationFailure("fixture")
        }
    }
    #expect(try Data(contentsOf: config) == edited)
    try FileManager.default.removeItem(at: root.appendingPathComponent(".irnbru-config.lock"))
    try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(".irnbru-config.lock").path, withDestinationPath: config.path)
    #expect(throws: (any Error).self) { try SSHClientConfiguration.update(enabled: true, directory: root.path) {} }
    #expect(try Data(contentsOf: config) == edited)
}

@Test func sshRoutingMigratesOnlyAnUneditedLeadingLegacyBlock() throws {
    let legacy = Data(String(decoding: SSHClientConfiguration.block, as: UTF8.self)
        .replacingOccurrences(of: ".local/share/irnbru/", with: ".local/share/automic-vault5/").utf8)
    let user = Data("Host example\n  User me\n".utf8)
    #expect(try SSHClientConfiguration.contents(legacy + user, enabled: true) == SSHClientConfiguration.block + user)
    #expect(try SSHClientConfiguration.contents(legacy + user, enabled: false) == user)
    #expect(throws: (any Error).self) { try SSHClientConfiguration.contents(user + legacy, enabled: true) }
    let edited = Data(String(decoding: legacy, as: UTF8.self).replacingOccurrences(of: "ssh-agent.sock", with: "custom.sock").utf8)
    #expect(throws: (any Error).self) { try SSHClientConfiguration.contents(edited + user, enabled: true) }
}
