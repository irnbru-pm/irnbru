import Foundation
import IrnBruAuthorization

/// Keep other SSH commands in place so Git inherits them again on disable.
enum GitSSHConfiguration {
    static func update(enabled: Bool, home: String = NSHomeDirectory(), commit: () throws -> Void) throws {
        func git(_ arguments: [String]) throws -> Int32 {
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.currentDirectoryURL = URL(fileURLWithPath: "/")
            task.environment = ["HOME": home, "PATH": "/usr/bin:/bin"]
            if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], home == NSHomeDirectory() {
                task.environment?["XDG_CONFIG_HOME"] = xdg
            }
            task.arguments = ["config", "--global"] + arguments
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            return task.terminationStatus
        }
        let key = "core.sshCommand", command = GitSSHOperation.sshCommand
        let found = try git(["--fixed-value", "--get-all", key, command])
        guard found == 0 || found == 1 else { throw AuthorizationFailure("Cannot read your global Git configuration.") }
        guard enabled != (found == 0) else { try commit(); return }
        func set(_ on: Bool) throws {
            let args = on ? ["--add", key, command] : ["--fixed-value", "--unset-all", key, command]
            guard try git(args) == 0 else { throw AuthorizationFailure("Cannot update your global Git configuration.") }
        }
        try set(enabled)
        do { try commit() } catch {
            try set(!enabled)
            throw error
        }
    }
}
