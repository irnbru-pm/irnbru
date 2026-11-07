import Darwin
import Foundation
import Testing
import CProcessInfo
import AV5Authorization

@Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh"])
func snapshotRunnerPreservesArgumentsAndHasAnOriginalParent(_ interpreter: String) throws {
    var fds: [Int32] = [0, 0]
    #expect(pipe(&fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    let arguments = [interpreter] + (interpreter == "/bin/zsh" ? ["-f"] : []) + ["/dev/fd/3", "two words", "$(false)"]
    let argv = arguments.map { strdup($0) } + [nil]
    let envp = [strdup("AV_RUN=1"), nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var child: Int32 = 0
    try #require(av_spawn_script(interpreter, argv, envp, fds[0], &child) == 0)
    var reaped = false
    defer { if !reaped { kill(child, SIGKILL); var result: Int32 = 0; waitpid(child, &result, 0) } }
    let execution = try ProcessExecution.capture(child)
    var raw = AVProcessIdentity(), parent = AVProcessIdentity()
    #expect(av_process_identity(child, &raw))
    #expect(av_original_parent_identity(&raw, &parent))
    #expect(parent.pid == getpid())
    #expect(try processArguments(child) == Array(arguments.dropFirst()))
    let payload = "[ \"$AV_RUN\" = 1 ] && [ \"$1\" = 'two words' ] && [ \"$2\" = '$(false)' ] || exit 9\nexit 73\n"
    let written = payload.withCString { write(fds[1], $0, strlen($0)) }
    #expect(written == payload.utf8.count)
    #expect(kill(child, SIGCONT) == 0)
    var result: Int32 = 0
    #expect(waitpid(child, &result, 0) == child); reaped = true
    #expect(result == 73 << 8)
    #expect(throws: (any Error).self) { try execution.validate() }
}
