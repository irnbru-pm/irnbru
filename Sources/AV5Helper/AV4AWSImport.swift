import Foundation
import Security
import AV5Authorization

// AV4 authorizes FD delivery to this signed helper. No secret is placed in
// arguments, environment variables, temporary files, or diagnostic output.
enum AV4AWSImport {
    static let receiverArgument = "--receive-av4-aws"

    static func receive() -> Int32 {
        do {
            func read(_ fd: Int32) throws -> String {
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                var data = Data()
                while let chunk = try handle.read(upToCount: 16385 - data.count), !chunk.isEmpty {
                    data.append(chunk)
                    guard data.count <= 16384 else { throw AuthorizationFailure("Imported credential is too large.") }
                }
                guard !data.isEmpty, data.count <= 16384, let value = String(data: data, encoding: .utf8) else {
                    throw AuthorizationFailure("Invalid imported credential.")
                }
                return value
            }
            let value = AWSCredentials(accessKeyID: try read(3), secretAccessKey: try read(4))
            try FileHandle.standardOutput.write(contentsOf: JSONEncoder().encode(value))
            return 0
        } catch { return 1 }
    }

    static func load() throws -> String {
        let av = URL(fileURLWithPath: "/usr/local/bin/av")
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let identity = "anchor apple generic and identifier \"com.automicvault.av\" and certificate leaf[subject.OU] = \"ZU76A67LGU\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecStaticCodeCreateWithPath(av as CFURL, [], &code) == errSecSuccess,
              SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
              let code, let requirement,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess,
              let receiver = Bundle.main.executableURL else {
            throw AuthorizationFailure("Install the signed AV4 command at /usr/local/bin/av to import credentials.")
        }
        let process = Process(), output = Pipe()
        process.executableURL = av
        process.arguments = ["inject", "--mode=fd", "+AWS_ACCESS_KEY_ID:3", "+AWS_SECRET_ACCESS_KEY:4", "--", receiver.path, receiverArgument]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory()]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        output.fileHandleForWriting.closeFile()
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 16385 - data.count), !chunk.isEmpty {
            data.append(chunk)
            guard data.count <= 16384 else {
                process.terminate()
                throw AuthorizationFailure("Imported AWS credential exceeds the supported size.")
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0, let value = String(data: data, encoding: .utf8), !value.isEmpty else {
            throw AuthorizationFailure("AV4 import was cancelled or failed. AV4 must be running and contain both AWS secrets.")
        }
        return value
    }
}
