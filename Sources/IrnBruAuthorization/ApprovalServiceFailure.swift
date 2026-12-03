import CProcessInfo
@preconcurrency import XPC

/// Diagnose a failed reply without sending another approval request.
public func approvalServiceFailure(reply: xpc_object_t, service: String) -> AuthorizationFailure {
    approvalServiceFailure(reply: reply, service: service, lookup: { av_service_lookup_status($0) })
}

func approvalServiceFailure(reply: xpc_object_t, service: String, lookup: (String) -> Int32) -> AuthorizationFailure {
    func deniedLookup(_ name: String) -> String {
        "macOS denied mach-lookup for \(name). Request sandbox permission for mach-lookup on that service, then retry the same command as the current user."
    }

    if xpc_get_type(reply) == XPC_TYPE_DICTIONARY {
        if let message = xpc_dictionary_get_string(reply, "error") {
            return AuthorizationFailure(String(cString: message))
        }
        return AuthorizationFailure("IrnBru returned an invalid approval reply from \(service).")
    }
    if reply === XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT {
        if lookup("com.apple.trustd.agent") == BOOTSTRAP_NOT_PRIVILEGED {
            return AuthorizationFailure("XPC could not authenticate the IrnBru helper for \(service). \(deniedLookup("com.apple.trustd.agent"))")
        }
        return AuthorizationFailure("The helper for \(service) failed IrnBru’s code-signing check. Verify your IrnBru installation.")
    }
    if reply === XPC_ERROR_CONNECTION_INTERRUPTED {
        return AuthorizationFailure("The connection to the IrnBru approval service (\(service)) was interrupted.")
    }

    switch lookup(service) {
    case BOOTSTRAP_NOT_PRIVILEGED:
        return AuthorizationFailure(deniedLookup(service))
    case BOOTSTRAP_UNKNOWN_SERVICE:
        return AuthorizationFailure("The IrnBru approval service (\(service)) is missing from this login session. Open IrnBru in your desktop session and retry there.")
    case BOOTSTRAP_SUCCESS:
        return AuthorizationFailure("The IrnBru approval service (\(service)) is registered, but its XPC connection failed.")
    default:
        return AuthorizationFailure("Could not reach the IrnBru approval service (\(service)) from this login session.")
    }
}
