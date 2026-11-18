import Foundation
import IrnBruCore
import IrnBruAuthorization

// Signed as the management role for local integration tests only. Never bundled.
// Refuses to act on any request outside the synthetic .invalid test fixture.
@main
@MainActor struct StageThreeProbe {
    static func main() async {
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) { print("FAIL: probe timed out"); exit(2) }
        do { try await run() } catch { print("FAIL: \(error.localizedDescription)"); exit(1) }
    }
    static func run() async throws {
        let connection = NSXPCConnection(machServiceName: Identity.service)
        connection.setCodeSigningRequirement(Identity.requirement(for: Identity.helper))
        connection.remoteObjectInterface = NSXPCInterface(with: EngineService.self)
        connection.activate()
        defer { connection.invalidate() }
        guard let peer = connection.remoteObjectProxyWithErrorHandler({ error in print("FAIL: management connection: \(error.localizedDescription)"); exit(1) }) as? EngineService else { throw AuthorizationFailure("No management peer") }
        let mode = CommandLine.arguments.dropFirst().first ?? "snapshot"
        if mode == "snapshot" {
            let state = try await snapshot(peer)
            print("Pending: \(state.requests.count); grants: \(state.grants.count); denials: \(state.denials.count); Touch ID: \(state.policy.requireTouchID)")
            return
        }
        let state = try await snapshot(peer)
        guard !state.policy.requireTouchID || mode == "race" || mode.hasPrefix("deny") else { throw AuthorizationFailure("Interactive biometric policy is enabled; refusing unattended test.") }
        guard state.requests.allSatisfy(isFixture) else { throw AuthorizationFailure("Non-fixture request is pending; refusing test.") }
        let candidates = mode == "denyTwoMinutes" ? state.requests.filter(\.canDenyTwoMinutes) : state.requests
        guard let request = candidates.first else { throw AuthorizationFailure("No eligible synthetic request") }
        let action = mode == "race" ? "allow" : mode
        guard ["allow", "deny", "denyTwoMinutes", "allowTenMinutes"].contains(action) else { throw AuthorizationFailure("Unsupported test action") }
        if mode == "race" {
            let first = Task { @MainActor in await decide(peer, id: request.id, action: "deny") }
            let second = Task { @MainActor in await decide(peer, id: request.id, action: "deny") }
            let results = await [first.value, second.value]
            guard results.filter({ $0?.contains("no longer pending") == true }).count == 1 else {
                throw AuthorizationFailure("Concurrent decision was not consumed exactly once")
            }
            print("Concurrent decisions: exactly one consumed request")
        } else {
            let result = await decide(peer, id: request.id, action: action)
            if action.hasPrefix("deny") {
                guard result?.contains("Denied") == true else { throw AuthorizationFailure("Expected denial") }
            } else if let result { throw AuthorizationFailure(result) }
            let replay = await decide(peer, id: request.id, action: "allow")
            guard replay?.contains("no longer pending") == true else { throw AuthorizationFailure("Replay was not rejected") }
            print("\(action): completed; replay rejected")
        }
    }
    static func isFixture(_ request: ApprovalSummary) -> Bool {
        request.credential.hasPrefix("GH_TOKEN_IRNBRU_INTEGRATION_INVALID") && request.details.contains("irnbru-integration.invalid")
    }
    static func snapshot(_ peer: EngineService) async throws -> ApprovalSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            peer.approvalState { data, error in
                do {
                    guard let data, data.count <= 1024 * 1024 else { throw AuthorizationFailure(error ?? "Missing snapshot") }
                    continuation.resume(returning: try JSONDecoder().decode(ApprovalSnapshot.self, from: data))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
    static func decide(_ peer: EngineService, id: UUID, action: String) async -> String? {
        await withCheckedContinuation { continuation in
            peer.decideApproval(id.uuidString, action: action, configuration: nil) { continuation.resume(returning: $0) }
        }
    }
}
