import Darwin
import Foundation
import Security
import Testing
import CProcessInfo
import IrnBruAuthorization

@Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/bru/bin/bash"].filter { FileManager.default.isExecutableFile(atPath: $0) })
func snapshotRunnerPreservesArgumentsAndHasAnOriginalParent(_ interpreter: String) throws {
    var fds: [Int32] = [0, 0]
    #expect(pipe(&fds) == 0)
    defer { close(fds[0]); close(fds[1]) }
    let declaration = try ScriptDeclaration(contents: Data("#!\(interpreter)\n# --- irnbru\n# capabilities: {}\n# ---\n".utf8))
    let arguments = [interpreter] + (try declaration.interpreterArguments(["two words", "$(false)"], scriptPath: "/example"))
    let argv = arguments.map { strdup($0) } + [nil]
    let envp = [strdup("AV_RUN=1"), nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var child: Int32 = 0
    try #require(av_spawn_script(try declaration.executable, argv, envp, fds[0], &child) == 0)
    var reaped = false
    defer { if !reaped { kill(child, SIGKILL); var result: Int32 = 0; waitpid(child, &result, 0) } }
    let execution = try ProcessExecution.capture(child)
    #expect(execution.path == (try declaration.executable))
    if interpreter.hasPrefix("/bin/") {
        var requirement: SecRequirement?
        try #require(SecRequirementCreateWithString("anchor apple" as CFString, [], &requirement) == errSecSuccess)
        #expect(liveProcessSigningInformation(pid: child, requirement: try #require(requirement))?.matchesRequirement == true)
    }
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

@Test(arguments: ["/usr/bin/python3", "/opt/bru/bin/uv"].filter { FileManager.default.isExecutableFile(atPath: $0) })
func fileInterpreterRunsWithSiblingImports(_ interpreter: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let script = directory.appendingPathComponent("my script.py")
    let contents = Data("#!\(interpreter)\n# --- irnbru\n# policies: {}\n# ---\nimport sibling, sys\nsys.exit(sibling.status if sys.argv[1:] == ['two words'] else 9)\n".utf8)
    try contents.write(to: script)
    try Data("status = 73\n".utf8).write(to: directory.appendingPathComponent("sibling.py"))
    let declaration = try ScriptDeclaration(contents: contents)
    let arguments = try declaration.interpreterArguments(["two words"], scriptPath: script.path)
    let argv = ([interpreter] + arguments).map { strdup($0) } + [nil]
    let env = ProcessInfo.processInfo.environment.merging(["UV_OFFLINE": "1", "UV_NO_PROJECT": "1"]) { _, new in new }
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var child: Int32 = 0
    try #require(av_spawn_script(try declaration.executable, argv, envp, -1, &child) == 0)
    defer { if child > 0 { kill(child, SIGKILL); waitpid(child, nil, 0) } }
    #expect(try ProcessExecution.capture(child).path == declaration.executable)
    #expect(try processArguments(child) == arguments)
    try #require(kill(child, SIGCONT) == 0)
    var status: Int32 = 0
    let deadline = ContinuousClock.now + .seconds(10)
    var finished: pid_t
    repeat {
        finished = waitpid(child, &status, WNOHANG)
        if finished == 0 { usleep(10_000) }
    } while finished == 0 && ContinuousClock.now < deadline
    try #require(finished == child)
    child = 0
    #expect(status == 73 << 8)
}
