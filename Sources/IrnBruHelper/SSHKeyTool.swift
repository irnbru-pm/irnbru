import Foundation
import Security
import CProcessInfo
import IrnBruAuthorization

// Reuses AV4's OpenSSH parser and signing implementation in a signed child.
// Private keys travel only through pipes between helper-owned processes.
enum SSHKeyTool {
    static func run(_ operation: String, credential: String = "", packet: Data = Data()) async throws -> Data {
        let url = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/IrnBruSSHKey")
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do { continuation.resume(returning: try invoke(url, operation: operation, credential: credential, packet: packet)) }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
    private static func invoke(_ url: URL, operation: String, credential: String, packet: Data) throws -> Data {
        var code: SecStaticCode?, requirement: SecRequirement?
        let identity = "anchor apple generic and identifier \"dev.mxcl.irnbru.ssh-key\" and certificate leaf[subject.OU] = \"ZU76A67LGU\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
              let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else { throw AuthorizationFailure("SSH key processor failed signature verification.") }
        let request = try JSONSerialization.data(withJSONObject: ["operation": operation, "credential": credential, "packet": Array(packet)])
        guard request.count <= 2 * 1024 * 1024 else { throw AuthorizationFailure("SSH request is too large.") }
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = url; process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() }; input.fileHandleForWriting.closeFile(); output.fileHandleForReading.closeFile() }
        // A writable bundle can change between static validation and spawn. Send
        // no private material until the actual child passes live verification.
        let execution = try ProcessExecution.capture(process.processIdentifier)
        var child = AVProcessIdentity(), parent = AVProcessIdentity()
        guard av_process_identity(process.processIdentifier, &child),
              av_original_parent_identity(&child, &parent), parent.pid == getpid(),
              let signing = liveProcessSigningInformation(pid: process.processIdentifier, requirement: requirement),
              signing.matchesRequirement,
              launcherRuntimeProtection(signingInformation: signing.information) == .hardened,
              (signing.information[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]).isEmpty else {
            throw AuthorizationFailure("SSH key processor failed live identity verification.")
        }
        try execution.validate()
        output.fileHandleForWriting.closeFile()
        try input.fileHandleForWriting.write(contentsOf: request)
        input.fileHandleForWriting.closeFile()
        var result = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 1024 * 1024 + 1 - result.count), !chunk.isEmpty {
            result.append(chunk)
            guard result.count <= 1024 * 1024 else { throw AuthorizationFailure("SSH response is too large.") }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw AuthorizationFailure("SSH key or authentication request is unsupported or invalid.") }
        return result
    }
}
