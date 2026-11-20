import Foundation
import Darwin
import Security
@preconcurrency import XPC
import IrnBruAuthorization

func request(_ operation: String, fields: (xpc_object_t) throws -> Void = { _ in }) throws -> (String, xpc_connection_t) {
    let connection = xpc_connection_create_mach_service("dev.mxcl.irnbru.aws", nil, 0)
    let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.helper\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else { throw AuthorizationFailure("Cannot verify approval service.") }
    xpc_connection_set_event_handler(connection) { _ in }
    xpc_connection_activate(connection)
    let message = xpc_dictionary_create_empty()
    xpc_dictionary_set_string(message, "op", operation)
    try fields(message)
    let response = xpc_connection_send_message_with_reply_sync(connection, message)
    guard xpc_get_type(response) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_bool(response, "ok") else {
        xpc_connection_cancel(connection)
        let text = xpc_get_type(response) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(response, "error").map(String.init(cString:)) : nil
        throw AuthorizationFailure(text ?? "IrnBru approval service is unavailable. Open the menu bar app.")
    }
    return (xpc_dictionary_get_string(response, "value").map(String.init(cString:)) ?? "", connection)
}
func inheritedConfig(_ value: String) throws -> Int32 {
    var path = Array((NSTemporaryDirectory() + "/irnbru-aws.XXXXXX").utf8CString)
    let fd = mkstemp(&path)
    guard fd >= 0 else { throw AuthorizationFailure("Cannot create AWS configuration.") }
    _ = unlink(path)
    do {
        try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: Data(value.utf8))
        guard lseek(fd, 0, SEEK_SET) == 0, fcntl(fd, F_SETFD, 0) == 0 else { throw AuthorizationFailure("Cannot prepare AWS configuration.") }
        return fd
    } catch { close(fd); throw error }
}
func run() throws -> Int32 {
    guard geteuid() != 0 else { throw AuthorizationFailure("Run managed AWS CLI as your normal user.") }
    let arguments = Array(CommandLine.arguments.dropFirst())
    if AWSInvocation.isCredentialRequest(arguments) {
        let (value, connection) = try request("credentials")
        defer { xpc_connection_cancel(connection) }
        print(value); return 0
    }
    // Resolve our own kernel-reported executable, never argv[0] or a mutable
    // public command link. Retained launchers use their matching vendor tree.
    var executable = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(getpid(), &executable, UInt32(executable.count)) > 0 else { throw AuthorizationFailure("Cannot locate AWS launcher.") }
    let path = String(cString: executable)
    let prefix = "/opt/bru/pkg/aws-cli/", suffix = "/bin/aws"
    let digest = String(path.dropFirst(prefix.count).dropLast(suffix.count))
    guard path.hasPrefix(prefix), path.hasSuffix(suffix), digest.count == 64,
          digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw AuthorizationFailure("Install AWS CLI in the IrnBru app first.") }
    let target = prefix + digest + "/vendor/aws"

    let environment = ProcessInfo.processInfo.environment
    let metadata = AWSInvocation.isMetadata(arguments)
    let profile = metadata ? "default" : try AWSInvocation.profile(arguments, environment: environment)
    var connection: xpc_connection_t?
    let generated: String
    if metadata { generated = "" }
    else {
        let configPath = environment["AWS_CONFIG_FILE"] ?? (NSHomeDirectory() + "/.aws/config")
        let fd = open(configPath, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        var config = Data()
        if fd >= 0 {
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= 256 * 1024 else { throw AuthorizationFailure("AWS config must be a bounded regular file.") }
            config = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 256 * 1024 + 1) ?? Data()
        } else if errno != ENOENT { throw AuthorizationFailure("Cannot read AWS config.") }
        guard config.count <= 256 * 1024 else { throw AuthorizationFailure("AWS config is too large.") }
        let consoleAction = try AWSInvocation.consoleAction(arguments)
        let result = try request(consoleAction == nil ? "register" : "console-session") { message in
            xpc_dictionary_set_bool(message, "irnbru_credentials", true)
            xpc_dictionary_set_string(message, "target", target)
            xpc_dictionary_set_string(message, "profile", profile)
            config.withUnsafeBytes { xpc_dictionary_set_data(message, "config", $0.baseAddress, $0.count) }
        }
        generated = result.0; connection = result.1
        if try consoleAction != nil || AWSInvocation.ssoAction(arguments) != nil {
            xpc_connection_cancel(result.1)
            print(result.0); return 0
        }
    }
    defer { if let connection { xpc_connection_cancel(connection) } }
    let config = try inheritedConfig(generated); defer { close(config) }
    var safe: [String: String] = [:]
    for (key, value) in environment where ["TERM", "COLORTERM", "LANG", "LC_ALL", "TMPDIR", "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy", "CODEX_THREAD_ID", "CLAUDE_CODE_SESSION_ID"].contains(key) || key.hasPrefix("LC_") { safe[key] = value }
    safe.merge(["HOME": "/var/empty", "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "AWS_PROFILE": profile, "AWS_CONFIG_FILE": "/dev/fd/\(config)", "AWS_SHARED_CREDENTIALS_FILE": "/dev/null", "AWS_EC2_METADATA_DISABLED": "true", "AWS_PAGER": "", "PAGER": "cat", "AWS_CLI_AUTO_PROMPT": "off"]) { _, new in new }
    // posix_spawn preserves this unlinked config descriptor; Foundation Process
    // closes nonstandard descriptors. The parent stays live to bind registration.
    let argv = ([target] + arguments).map { strdup($0) } + [nil]
    let envp = safe.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
    var pid: pid_t = 0
    let status = argv.withUnsafeBufferPointer { a in envp.withUnsafeBufferPointer { e in
        posix_spawn(&pid, target, nil, nil, UnsafeMutablePointer(mutating: a.baseAddress!), UnsafeMutablePointer(mutating: e.baseAddress!))
    } }
    guard status == 0 else { throw AuthorizationFailure("Cannot launch AWS CLI: \(String(cString: strerror(status)))") }
    var result: Int32 = 0
    while waitpid(pid, &result, 0) == -1 { if errno != EINTR { throw AuthorizationFailure("Cannot wait for AWS CLI.") } }
    return result & 0x7f == 0 ? (result >> 8) & 0xff : 128 + (result & 0x7f)
}
do { exit(try run()) }
catch { fputs("aws: \(error.localizedDescription)\n", stderr); exit(1) }
