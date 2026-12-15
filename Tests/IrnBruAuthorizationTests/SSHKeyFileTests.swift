import Foundation
import Darwin
import Testing
@testable import IrnBruAuthorization

private func fixture(_ directory: URL, name: String, passphrase: String, algorithm: String = "ed25519") throws -> String {
    let path = directory.appendingPathComponent(name).path
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
    // Disposable test values only; production passphrases never travel in argv.
    process.arguments = ["-q", "-t", algorithm, "-a", "1", "-N", passphrase, "-f", path]
    process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
    try process.run(); process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return path
}

@Test func sshKeyFileRejectsEncryptedRSA() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = try fixture(directory, name: "id_rsa", passphrase: "disposable", algorithm: "rsa")
    let file = try SSHKeyFile.read(path, directory: directory.path)
    #expect(!file.supported)
    #expect(file.status == "Unsupported algorithm")
    #expect(throws: (any Error).self) { try file.credential(passphrase: "disposable") }
}

@Test func sshKeyFileBindsEncryptedBytesPathAndPublicKey() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = try fixture(directory, name: "encrypted", passphrase: "disposable")
    let file = try SSHKeyFile.read(path, directory: directory.path)
    #expect(file.supported)
    let key = SSHAgentCredential(name: "fixture", publicKey: file.publicKey, path: path, fileDigest: file.digest)
    #expect(file.matches(key))
    #expect(!file.matches(SSHAgentCredential(name: "wrong", publicKey: "ssh-ed25519 YWJj", path: path, fileDigest: file.digest)))
    #expect(!file.matches(SSHAgentCredential(name: "wrong", publicKey: file.publicKey, path: path + "other", fileDigest: file.digest)))
    #expect(throws: (any Error).self) { try file.credential(passphrase: "") }
    let value = try JSONSerialization.jsonObject(with: Data(file.credential(passphrase: "disposable").utf8)) as! [String: Any]
    #expect(value["require_encrypted"] as? Bool == true)
    #expect(value["passphrase"] as? String == "disposable")
    try (file.contents + "\n").write(toFile: path, atomically: false, encoding: .utf8)
    #expect(try !SSHKeyFile.read(path, directory: directory.path).matches(key))
    try FileManager.default.removeItem(atPath: path)
    #expect(throws: (any Error).self) { try SSHKeyFile.read(path, directory: directory.path) }
}

@Test func sshKeyFileRejectsPlaintextUnsafePermissionsSymlinksAndOtherDirectories() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = try fixture(directory, name: "plain", passphrase: "")
    let file = try SSHKeyFile.read(path, directory: directory.path)
    #expect(!file.supported)
    #expect(throws: (any Error).self) { try file.credential(passphrase: "anything") }
    let link = directory.appendingPathComponent("link").path
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: path)
    #expect(throws: (any Error).self) { try SSHKeyFile.read(link, directory: directory.path) }
    #expect(throws: (any Error).self) { try SSHKeyFile.read(path, directory: directory.path + "/other") }
    chmod(path, 0o644)
    #expect(throws: (any Error).self) { try SSHKeyFile.read(path, directory: directory.path) }
    chmod(path, 0o600); chmod(directory.path, 0o777)
    #expect(throws: (any Error).self) { try SSHKeyFile.read(path, directory: directory.path) }
}

@Test func sshFileMetadataRoundTripsAndLegacyKeysRemainReadable() throws {
    let old = SSHAgentCredential(name: "legacy", publicKey: "ssh-ed25519 YWJj")
    let file = SSHAgentCredential(name: "file", publicKey: "ssh-ed25519 ZGVm", path: "/Users/test/.ssh/key", fileDigest: String(repeating: "a", count: 64))
    let config = SSHAgentConfiguration(enabled: true, credentials: [old, file])
    #expect(config.isValid)
    #expect(try JSONDecoder().decode(SSHAgentConfiguration.self, from: JSONEncoder().encode(config)) == config)
    let legacy = Data("{\"id\":\"legacy\",\"name\":\"Original\",\"publicKey\":\"ssh-ed25519 YWJj\"}".utf8)
    #expect(try JSONDecoder().decode(SSHAgentCredential.self, from: legacy).path == nil)
    #expect(!SSHAgentConfiguration(enabled: true, credentials: [SSHAgentCredential(name: "invalid", publicKey: old.publicKey, path: "/key")]).isValid)
}
