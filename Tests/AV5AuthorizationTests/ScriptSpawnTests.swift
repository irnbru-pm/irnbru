import Darwin
import Foundation
import Security
import Testing
import CProcessInfo
import AV5Authorization

@Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh"])
func snapshotRunnerPreservesArgumentsAndHasAnOriginalParent(_ interpreter: String) throws {
    var fds: [Int32] = [0, 0]
    #expect(pipe(&fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    let declaration = try ScriptDeclaration(contents: Data("#!\(interpreter)\n# --- automic-vault\n# capabilities: {}\n# ---\n".utf8))
    let arguments = [interpreter] + (try declaration.interpreterArguments(["two words", "$(false)"]))
    let argv = arguments.map { strdup($0) } + [nil]
    let envp = [strdup("AV_RUN=1"), nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var child: Int32 = 0
    try #require(av_spawn_script(try declaration.executable, argv, envp, fds[0], &child) == 0)
    var reaped = false
    defer { if !reaped { kill(child, SIGKILL); var result: Int32 = 0; waitpid(child, &result, 0) } }
    let execution = try ProcessExecution.capture(child)
    #expect(execution.path == (try declaration.executable))
    var requirement: SecRequirement?
    try #require(SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess)
    #expect(liveProcessSigningInformation(pid: child, requirement: try #require(requirement))?.matchesRequirement == true)
    var raw = AVProcessIdentity(), parent = AVProcessIdentity()
    #expect(av_process_identity(child, &raw))
    #expect(av_original_parent_identity(&raw, &parent))
    #expect(parent.pid == getpid())
    #expect(try processArguments(child) == Array(arguments.dropFirst()))
    // Consume the initial spawn stop, then observe the shell's own stop after startup.
    var stopped: Int32 = 0
    #expect(waitpid(child, &stopped, WUNTRACED) == child)
    let payload = "kill -STOP $$\n[ \"$AV_RUN\" = 1 ] && [ \"$1\" = 'two words' ] && [ \"$2\" = '$(false)' ] || exit 9\nexit 73\n"
    #expect(payload.withCString { write(fds[1], $0, strlen($0)) } == payload.utf8.count)
    close(fds[1]); fds[1] = -1
    #expect(kill(child, SIGCONT) == 0)
    #expect(waitpid(child, &stopped, WUNTRACED) == child)
    try execution.validate()
    #expect(kill(child, SIGCONT) == 0)
    var result: Int32 = 0
    #expect(waitpid(child, &result, 0) == child); reaped = true
    #expect(result == 73 << 8)
    #expect(throws: (any Error).self) { try execution.validate() }
}
