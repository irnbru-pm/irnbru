#include <xpc/xpc.h>
#include <stdio.h>
#include <string.h>

extern void bru_vault_approval_required(void);

// Only an authenticated AV service may return approval. Caller admission and
// operation classification are AV's responsibility; no fallback is permitted.
int bru_vault_authorize(const char *cwd, const char *const *args, size_t count,
                         char *error, size_t capacity) {
    xpc_connection_t connection = xpc_connection_create_mach_service(
        "com.automicvault.av2.approval", NULL, 0);
    if (!connection) { snprintf(error, capacity, "cannot connect to Automic Vault"); return 1; }
    const char *requirement = "anchor apple generic and certificate leaf[subject.OU] = ZU76A67LGU and identifier \"com.automicvault\"";
    if (xpc_connection_set_peer_code_signing_requirement(connection, requirement)) {
        snprintf(error, capacity, "cannot authenticate Automic Vault");
        xpc_release(connection); return 1;
    }
    xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {
        if (xpc_get_type(event) != XPC_TYPE_DICTIONARY) return;
        const char *name = xpc_dictionary_get_string(event, "event");
        if (name && !strcmp(name, "human-approval-required")) bru_vault_approval_required();
    });
    xpc_connection_activate(connection);
    xpc_object_t request = xpc_dictionary_create_empty();
    xpc_dictionary_set_string(request, "op", "authorize");
    xpc_dictionary_set_string(request, "target", "/opt/bru/libexec/bru");
    xpc_dictionary_set_string(request, "tool", "bru");
    xpc_dictionary_set_string(request, "cwd", cwd);
    xpc_dictionary_set_uint64(request, "bru_protocol", 1);
    xpc_object_t array = xpc_array_create_empty();
    for (size_t i = 0; i < count; i++) xpc_array_set_string(array, XPC_ARRAY_APPEND, args[i]);
    xpc_dictionary_set_value(request, "args", array);
    xpc_release(array);
    xpc_object_t empty = xpc_array_create_empty();
    xpc_dictionary_set_value(request, "keys", empty);
    xpc_dictionary_set_value(request, "env_conflicts", empty);
    xpc_release(empty);
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(connection, request);
    int result = 1;
    if (reply && xpc_get_type(reply) == XPC_TYPE_DICTIONARY) {
        // Require an explicit bru protocol acknowledgement, not a generic
        // "unknown command is read-only" answer from an older AV classifier.
        if (xpc_dictionary_get_uint64(reply, "bru_protocol") == 1 && xpc_dictionary_get_bool(reply, "ok")) result = 0;
        else {
            const char *reason = xpc_dictionary_get_string(reply, "error");
            snprintf(error, capacity, "%s", reason ? reason : "AV does not support authenticated bru approvals (protocol 1)");
        }
    } else snprintf(error, capacity, "Automic Vault is unavailable or rejected this client");
    if (reply) xpc_release(reply);
    xpc_release(request);
    xpc_connection_cancel(connection);
    xpc_release(connection);
    return result;
}
