import Foundation
import Darwin
@preconcurrency import XPC
import AV5Authorization

func run() throws -> Int32 {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard isGPGSigningInvocation(arguments) else {
        // Verification and key inspection remain GnuPG operations, as in AV4.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["gpg"] + arguments
        try process.run(); process.waitUntilExit(); return process.terminationStatus
    }
    guard geteuid() != 0 else { throw AuthorizationFailure("Run GPG signing as your normal user.") }
    var payload = Data()
    while let chunk = try FileHandle.standardInput.read(upToCount: min(65536, 16 * 1024 * 1024 + 1 - payload.count)), !chunk.isEmpty {
        payload.append(chunk)
        guard payload.count <= 16 * 1024 * 1024 else { throw AuthorizationFailure("Signing payload exceeds 16 MiB.") }
    }
    let connection = xpc_connection_create_mach_service("com.automicvault.av5.gpg", nil, 0)
    defer { xpc_connection_cancel(connection) }
    let requirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"com.automicvault.av5.helper\" and ! entitlement[\"com.apple.security.get-task-allow\"] exists"
    guard xpc_connection_set_peer_code_signing_requirement(connection, requirement) == 0 else { throw AuthorizationFailure("Cannot verify approval service.") }
    xpc_connection_set_event_handler(connection) { _ in }
    xpc_connection_activate(connection)
    let message = xpc_dictionary_create_empty()
    payload.withUnsafeBytes { xpc_dictionary_set_data(message, "payload", $0.baseAddress, $0.count) }
    let response = xpc_connection_send_message_with_reply_sync(connection, message)
    guard xpc_get_type(response) == XPC_TYPE_DICTIONARY, xpc_dictionary_get_bool(response, "ok"),
          let value = xpc_dictionary_get_value(response, "signature"), xpc_get_type(value) == XPC_TYPE_DATA,
          xpc_data_get_length(value) <= 1024 * 1024, let bytes = xpc_data_get_bytes_ptr(value) else {
        let error = xpc_get_type(response) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_string(response, "error").map(String.init(cString:)) : nil
        throw AuthorizationFailure(error ?? "IrnBru approval service is unavailable. Open the menu bar app.")
    }
    try FileHandle.standardOutput.write(contentsOf: Data(bytes: bytes, count: xpc_data_get_length(value)))
    fputs("[GNUPG:] SIG_CREATED D 1 10 00 0 0 0 0\n", stderr)
    return 0
}
do { exit(try run()) } catch { fputs("av-gpg: \(error.localizedDescription)\n", stderr); exit(1) }
