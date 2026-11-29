import Foundation
import Darwin
@preconcurrency import XPC
import IrnBruAuthorization
import CProcessInfo

func runScript(arguments: [String]) throws -> Int32 {
    var args = arguments
    if let first = args.first, first.hasPrefix("run ") { args = first.split(separator: " ").map(String.init) + args.dropFirst() }
    guard let operation = args.first, ["bless", "run", "unbless", "secret"].contains(operation) else { throw AuthorizationFailure("Usage: bru bless [-e | --endorse-launcher] PATH | bru run PATH [ARGS…] | bru unbless PATH") }
    args.removeFirst()
    var endorse = false
    if operation == "bless", ["-e", "--endorse-launcher"].contains(args.first ?? "") { endorse = true; args.removeFirst() }
    var requestedInterpreter: String?
    if operation == "run", args.first == "--", args.count >= 3 {
        args.removeFirst()
        let interpreter = args.removeFirst()
        requestedInterpreter = interpreter
        if URL(fileURLWithPath: interpreter).lastPathComponent == "uv",
           args.prefix(2).elementsEqual(["run", "--script"]) { args.removeFirst(2) }
    }
    guard !args.isEmpty else { throw AuthorizationFailure("Missing script path.") }
    let supplied = args.removeFirst()
    guard operation == "run" || args.isEmpty else { throw AuthorizationFailure("Unexpected arguments.") }
    let path = operation == "secret" ? "" : URL(fileURLWithPath: supplied).standardizedFileURL.resolvingSymlinksInPath().path
    let declaration = ["secret", "unbless"].contains(operation) ? nil : try ScriptDeclaration(contents: readBlessedScript(path: path))
    guard requestedInterpreter == nil || requestedInterpreter == declaration?.interpreter else { throw AuthorizationFailure("Interpreter does not match the Script Declaration.") }
    guard getuid() != 0, geteuid() == getuid(), args.count < 1024, args.joined().utf8.count < 128 * 1024 else { throw AuthorizationFailure("Invalid script execution context.") }
    let connection = xpc_connection_create_mach_service("dev.mxcl.irnbru.scripts", nil, 0)
    defer { xpc_connection_cancel(connection) }
    let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.helper\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else { throw AuthorizationFailure("Cannot verify the helper.") }
    xpc_connection_set_event_handler(connection) { _ in }; xpc_connection_activate(connection)
    func request(_ input: ScriptWireRequest) throws -> Data {
        let data = try JSONEncoder().encode(input), message = xpc_dictionary_create_empty()
        data.withUnsafeBytes { xpc_dictionary_set_data(message, "request", $0.baseAddress, $0.count) }
        let response = xpc_connection_send_message_with_reply_sync(connection, message)
        guard xpc_get_type(response) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_bool(response, "ok") else {
            let error = xpc_get_type(response) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(response, "error").map(String.init(cString:)) : nil
            throw AuthorizationFailure(error ?? "IrnBru approval service is unavailable. Open its menu bar app.")
        }
        guard let value = xpc_dictionary_get_value(response, "contents") else { return Data() }
        guard xpc_get_type(value) == XPC_TYPE_DATA, xpc_data_get_length(value) <= blessedScriptMaximumBytes else { throw AuthorizationFailure("Invalid snapshot.") }
        if xpc_data_get_length(value) == 0 { return Data() }
        guard let bytes = xpc_data_get_bytes_ptr(value) else { throw AuthorizationFailure("Invalid snapshot.") }
        return Data(bytes: bytes, count: xpc_data_get_length(value))
    }
    if operation == "secret" {
        let value = try request(ScriptWireRequest(operation, arguments: [supplied]))
        try FileHandle.standardOutput.write(contentsOf: value)
        return 0
    }
    let contents = try request(ScriptWireRequest(operation, path: path, arguments: args, endorse: endorse))
    guard operation == "run" else {
        print(operation == "bless" ? (contents.isEmpty ? "blessed" : "already blessed") : "revoked")
        return 0
    }
    guard let declaration, try ScriptDeclaration(contents: contents) == declaration else { throw AuthorizationFailure("The reviewed declaration changed.") }
    var fds: [Int32] = [-1, -1]
    if declaration.usesShellSnapshot {
        guard pipe(&fds) == 0 else { throw AuthorizationFailure("Cannot create snapshot pipe.") }
        _ = fcntl(fds[0], F_SETFD, FD_CLOEXEC); _ = fcntl(fds[1], F_SETFD, FD_CLOEXEC)
    }
    defer { for fd in fds where fd >= 0 { close(fd) } }
    var env = ProcessInfo.processInfo.environment
    for key in env.keys where key.hasPrefix("DYLD_") || ["BASH_ENV", "ENV", "SHELLOPTS", "BASHOPTS", "ZDOTDIR"].contains(key) || key.hasPrefix("BASH_FUNC_") { env.removeValue(forKey: key) }
    env["BRU_RUN"] = "1"
    env["AV_RUN"] = "1"; env["AV_SCRIPT_PATH"] = path; env["AV_SCRIPT_DIR"] = URL(fileURLWithPath: path).deletingLastPathComponent().path
    let executable = try declaration.executable
    let interpreterArgs = [declaration.interpreter] + (try declaration.interpreterArguments(args, scriptPath: path))
    let argv = interpreterArgs.map { strdup($0) } + [nil]
    let envp = env.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var child: Int32 = 0
    let status = av_spawn_script(executable, argv, envp, fds[0], &child)
    guard status == 0 else { throw AuthorizationFailure("Cannot start interpreter (\(status)).") }
    var waited = false
    defer { if !waited { kill(child, SIGKILL); var status: Int32 = 0; _ = waitpid(child, &status, 0) } }
    _ = try request(ScriptWireRequest("register", child: child))
    guard kill(child, SIGCONT) == 0 else { throw AuthorizationFailure("Interpreter exited before activation.") }
    if declaration.usesShellSnapshot {
        signal(SIGPIPE, SIG_IGN)
        try contents.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fds[1], bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                if count < 0 && errno == EPIPE { break }
                guard count > 0 else { throw AuthorizationFailure("Cannot deliver script snapshot.") }; offset += count
            }
        }
        close(fds[1]); fds[1] = -1
    }
    var result: Int32 = 0
    while waitpid(child, &result, 0) < 0 { if errno != EINTR { throw AuthorizationFailure("Cannot wait for script.") } }
    waited = true
    _ = try? request(ScriptWireRequest("finish"))
    return (result & 0x7f) == 0 ? (result >> 8) & 0xff : 128 + (result & 0x7f)
}
@_cdecl("bru_script_run")
public func bruScriptRun(_ count: Int32, _ arguments: UnsafePointer<UnsafePointer<CChar>?>?) -> Int32 {
    do {
        guard count > 0, count < 1028, let arguments else { throw AuthorizationFailure("Invalid script arguments.") }
        let values = try (0..<Int(count)).map { index -> String in
            guard let value = arguments[index], let text = String(validatingCString: value) else {
                throw AuthorizationFailure("Script arguments must be UTF-8.")
            }
            return text
        }
        return try runScript(arguments: values)
    } catch { fputs("bru: \(error.localizedDescription)\n", stderr); return 1 }
}
