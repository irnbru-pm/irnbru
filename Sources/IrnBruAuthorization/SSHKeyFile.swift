import Foundation
import Darwin
import CryptoKit

/// File inspection is advisory; the signed key processor verifies encryption and
/// the decrypted public key before enrollment or signing.
public struct SSHKeyFile: Sendable {
    public let path: String
    public let contents: String
    public let digest: String
    public let publicKey: String
    public let supported: Bool
    public let status: String

    public static func read(_ path: String, directory: String = NSHomeDirectory() + "/.ssh") throws -> Self {
        let url = URL(fileURLWithPath: path)
        guard url.path == path, url.deletingLastPathComponent().path == directory,
              !url.lastPathComponent.hasPrefix(".") else { throw AuthorizationFailure("Choose a key directly inside ~/.ssh.") }
        let dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard dir >= 0 else { throw AuthorizationFailure("SSH key directory is unavailable.") }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else { throw AuthorizationFailure("SSH key directory must be owned by you and not writable by others.") }
        let fd = openat(dir, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw AuthorizationFailure("SSH key is missing, unreadable, or a symbolic link.") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_mode & 0o077 == 0, info.st_size > 0, info.st_size <= 1024 * 1024 else {
            throw AuthorizationFailure("SSH key must be a private, user-owned regular file (chmod 600).")
        }
        let data = try file.read(upToCount: 1024 * 1024 + 1) ?? Data()
        guard data.count <= 1024 * 1024, let contents = String(data: data, encoding: .utf8) else { throw AuthorizationFailure("Invalid SSH key file.") }
        let lines = contents.split(whereSeparator: \.isNewline)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        if let first = lines.first, first.hasPrefix("-----BEGIN "), first.hasSuffix("PRIVATE KEY-----"), first != "-----BEGIN OPENSSH PRIVATE KEY-----" {
            return Self(path: path, contents: contents, digest: digest, publicKey: "", supported: false, status: "Unsupported key format — use OpenSSH")
        }
        guard lines.first == "-----BEGIN OPENSSH PRIVATE KEY-----", lines.last == "-----END OPENSSH PRIVATE KEY-----",
              var decoded = Data(base64Encoded: lines.dropFirst().dropLast().joined()), decoded.starts(with: Data("openssh-key-v1\0".utf8)) else {
            throw AuthorizationFailure("Not an OpenSSH private key.")
        }
        decoded = decoded.dropFirst(15)
        func integer() throws -> Int {
            guard decoded.count >= 4 else { throw AuthorizationFailure("Invalid OpenSSH key header.") }
            let value = decoded.prefix(4).reduce(0) { ($0 << 8) | Int($1) }; decoded = decoded.dropFirst(4); return value
        }
        func field() throws -> Data {
            let size = try integer()
            guard size <= decoded.count else { throw AuthorizationFailure("Invalid OpenSSH key header.") }
            let value = Data(decoded.prefix(size)); decoded = decoded.dropFirst(size); return value
        }
        let cipher = try field(), kdf = try field(), options = try field()
        guard try integer() == 1 else { throw AuthorizationFailure("Unsupported OpenSSH key count.") }
        let blob = try field()
        guard blob.count >= 4 else { throw AuthorizationFailure("Invalid public key.") }
        let size = blob.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard size <= blob.count - 4, let algorithm = String(data: blob.dropFirst(4).prefix(size), encoding: .utf8) else { throw AuthorizationFailure("Invalid public key algorithm.") }
        let encrypted = cipher != Data("none".utf8)
        let algorithmSupported = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"].contains(algorithm)
        let ciphers = ["aes128-cbc", "aes192-cbc", "aes256-cbc", "aes128-ctr", "aes192-ctr", "aes256-ctr", "aes128-gcm@openssh.com", "aes256-gcm@openssh.com", "chacha20-poly1305@openssh.com"]
        var validKDF = false
        if kdf == Data("bcrypt".utf8) {
            decoded = options
            _ = try field()
            let rounds = try integer()
            validKDF = (1...1024).contains(rounds) && decoded.isEmpty
        }
        let supported = encrypted && algorithmSupported && validKDF && ciphers.contains(String(decoding: cipher, as: UTF8.self))
        return Self(path: path, contents: contents, digest: digest,
                    publicKey: algorithm + " " + blob.base64EncodedString(), supported: supported,
                    status: !algorithmSupported ? "Unsupported algorithm" : !encrypted ? "No passphrase — unsupported" : !supported ? "Unsupported encryption" : "Passphrase protected")
    }
    public func credential(passphrase: String) throws -> String {
        guard supported, !passphrase.isEmpty, passphrase.utf8.count <= 16384 else { throw AuthorizationFailure("An encrypted OpenSSH key and a nonempty passphrase are required.") }
        let data = try JSONSerialization.data(withJSONObject: ["private_key": contents, "passphrase": passphrase, "require_encrypted": true])
        return String(decoding: data, as: UTF8.self)
    }
    public func matches(_ key: SSHAgentCredential) -> Bool {
        supported && key.path == path && key.fileDigest == digest && key.publicKeyData == SSHAgentCredential(name: "file", publicKey: publicKey).publicKeyData
    }
}
