import Foundation
import Security
import IrnBruInstallation

// The signed bundled CLI owns Homebrew parsing/version rules. It only reads
// protected inventory and public metadata; no installation or credential access.
enum HomebrewUpdates {
    static func check() async throws -> Data {
        let client = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("MacOS/bru")
        return try await Task.detached(priority: .userInitiated) {
            var code: SecStaticCode?, requirement: SecRequirement?
            let identity = "anchor apple generic and identifier \"dev.mxcl.irnbru.bru\" and certificate leaf[subject.OU] = \"ZU76A67LGU\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
            guard SecStaticCodeCreateWithPath(client as CFURL, [], &code) == errSecSuccess,
                  SecRequirementCreateWithString(identity as CFString, [], &requirement) == errSecSuccess,
                  let code, let requirement,
                  SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
                throw InstallError.message("Package update client failed signature verification.")
            }
            let process = Process(), output = Pipe()
            process.executableURL = client; process.arguments = ["--check-homebrew-updates"]
            process.environment = ["PATH": "/usr/bin:/bin", "HOME": "/var/empty"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output; process.standardError = FileHandle.nullDevice
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 70, execute: timeout)
            defer {
                timeout.cancel()
                if process.isRunning { process.terminate() }
                try? output.fileHandleForReading.close()
            }
            try output.fileHandleForWriting.close()
            var result = Data()
            while let bytes = try output.fileHandleForReading.read(upToCount: 1024 * 1024 + 1 - result.count), !bytes.isEmpty {
                result.append(bytes)
                guard result.count <= 1024 * 1024 else { throw InstallError.message("Package update response is too large.") }
            }
            process.waitUntilExit()
            if process.terminationReason == .uncaughtSignal {
                throw InstallError.message("Homebrew update checker stopped with signal \(process.terminationStatus). Try refreshing.")
            }
            guard process.terminationStatus == 0 else { throw InstallError.message("Homebrew update check failed or timed out. Try again.") }
            return result
        }.value
    }
}
