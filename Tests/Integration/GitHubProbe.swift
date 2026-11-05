import Foundation
@preconcurrency import XPC

@main enum GitHubProbe {
    static func main() { run() }
    nonisolated static func run() {
        let connection = xpc_connection_create_mach_service("com.automicvault.av5.approval", nil, 0)
        xpc_connection_set_event_handler(connection) { _ in }
        xpc_connection_activate(connection)
        let message = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(message, "op", "gh-delete")
        xpc_dictionary_set_string(message, "key", "GH_TOKEN_AV5_INTEGRATION_INVALID_SYNTHETIC")
        xpc_connection_send_message_with_reply(connection, message, .main) { reply in
            if xpc_get_type(reply) == XPC_TYPE_ERROR { print("Untrusted gh peer rejected"); exit(0) }
            guard !xpc_dictionary_get_bool(reply, "ok"),
                  let error = xpc_dictionary_get_string(reply, "error"),
                  String(cString: error).contains("managed") else {
                print("ERROR: unexpected reply from gh service"); exit(1)
            }
            print("Signed but unmanaged gh peer rejected"); exit(0)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { print("ERROR: probe timed out"); exit(2) }
        RunLoop.main.run()
    }
}
