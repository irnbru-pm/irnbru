import CProcessInfo
import Testing
@preconcurrency import XPC
@testable import IrnBruAuthorization

@Suite struct ApprovalServiceFailureTests {
    let service = "dev.mxcl.irnbru.aws"

    @Test func deniedLookupNamesTheRequiredPermission() {
        let failure = approvalServiceFailure(reply: XPC_ERROR_CONNECTION_INVALID, service: service) { name in
            #expect(name == service)
            return BOOTSTRAP_NOT_PRIVILEGED
        }
        #expect(failure.message.contains("denied mach-lookup for \(service)"))
        #expect(failure.message.contains("Request sandbox permission"))
    }

    @Test func missingServiceDirectsUserToTheirLoginSession() {
        let failure = approvalServiceFailure(reply: XPC_ERROR_CONNECTION_INVALID, service: service) { _ in
            BOOTSTRAP_UNKNOWN_SERVICE
        }
        #expect(failure.message.contains("Open IrnBru in your desktop session"))
        #expect(!failure.message.contains("Request sandbox permission"))
    }

    @Test func peerMismatchReportsIdentityFailureWithoutProbingPermissions() {
        let failure = approvalServiceFailure(reply: XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT, service: service) { _ in
            Issue.record("A lightweight peer mismatch must not trigger a lookup probe")
            return BOOTSTRAP_SUCCESS
        }
        #expect(failure.message.contains("failed IrnBru’s code-signing check"))
    }

    @Test func helperDenialPassesThroughWithoutProbingPermissions() {
        let reply = xpc_dictionary_create_empty()
        xpc_dictionary_set_string(reply, "error", "User declined")
        let failure = approvalServiceFailure(reply: reply, service: service) { _ in
            Issue.record("A helper denial should never trigger a lookup probe")
            return BOOTSTRAP_SUCCESS
        }
        #expect(failure.message == "User declined")
    }
}
