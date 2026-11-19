import Foundation
import IrnBruInstallation

enum MigrationCheck {
    // The signed worker's check mode reads catalog metadata only. Drain its pipe
    // off the main thread so a long dependency report cannot block the wizard.
    static func failures(for names: [String]) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try check(names) })
            }
        }
    }

    private static func check(_ names: [String]) throws -> [String: String] {
        let process = Process()
        process.executableURL = Bundle.main.bundleURL.appending(path: "Contents/Library/PrivilegedHelperTools/bru-prepare")
        process.arguments = ["--check-migration"] + names
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw InstallError.message(String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let failures = try JSONDecoder().decode([String: String].self, from: output)
        guard Set(failures.keys).isSubset(of: names) else {
            throw InstallError.message("The resolver returned an unexpected package name. Try again.")
        }
        return failures
    }
}
