#include "IrnBruHelperRequirement.h"
#include <stdio.h>
#include <string.h>

static void serve(xpc_connection_t listener) {
    xpc_connection_set_event_handler(listener, ^(xpc_object_t peer) {
        if (xpc_get_type(peer) != XPC_TYPE_CONNECTION) return;
        xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
            if (xpc_get_type(message) != XPC_TYPE_DICTIONARY) return;
            xpc_object_t reply = xpc_dictionary_create_reply(message);
            xpc_dictionary_set_string(reply, "result", "fixture");
            xpc_connection_send_message(peer, reply);
            xpc_release(reply);
        });
        xpc_connection_resume(peer);
    });
    xpc_connection_resume(listener);
    dispatch_main();
}

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    bool server = strcmp(argv[1], "server") == 0;
    xpc_connection_t connection = xpc_connection_create_mach_service(
        argv[2], NULL, server ? XPC_CONNECTION_MACH_SERVICE_LISTENER : 0);
    if (server) serve(connection);

    if (irnbru_require_helper(connection) != 0) return 2;
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {});
    xpc_connection_resume(connection);
    xpc_object_t request = xpc_dictionary_create_empty();
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(connection, request);
    if (xpc_get_type(reply) == XPC_TYPE_ERROR) {
        puts(xpc_dictionary_get_string(reply, XPC_ERROR_KEY_DESCRIPTION));
        return 1;
    }
    const char *result = xpc_dictionary_get_string(reply, "result");
    if (!result) return 2;
    puts(result);
    return strcmp(result, "fixture") != 0;
}
