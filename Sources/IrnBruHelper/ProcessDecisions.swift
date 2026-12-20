import CryptoKit
import Foundation
import IrnBruAuthorization

/// Human decisions for one verified CLI execution. No credential values or
/// fulfillment callbacks are retained. A hit still runs the normal transaction.
struct ProcessDecisions {
    struct Read: Equatable {
        private(set) var evidence: ExecutionEvidence
        let key: String
        let gate: String
        let classification: SecretGateRequestClassification
        let context: String
        let credential: UUID?
        let sessionDigest: SHA256.Digest?
        let policy: UUID
        let machine: UUID?
        let service: UUID?
        private(set) var launchers: [VerifiedLauncher]
        let task: AgentTaskIdentity
        let scripts: [ProcessExecution]
        let revisions: [UUID]
        let aws: AWSProfileChain?
        let destinations: [String?]
        let redactsRedirects: Bool
        let scoped: Bool

        func afterTrust(_ saved: LauncherSettings) -> Self? {
            guard launchers.isEmpty, let expected = evidence.expectedAfterTrust(saved) else { return nil }
            var next = self
            next.evidence = expected
            next.launchers = expected.launchers
            return next
        }
    }

    struct Scope {
        let client: ProcessExecution
        let read: Read?
    }

    @MainActor static func scope(_ entry: ToolApprovals.Pending, aws: AWSProfileChain?,
                                 destinations: [String?], service: UUID?, redactsRedirects: Bool,
                                 session: Data?) -> Scope? {
        let request = entry.request
        let evidence = request.evidence
        // Shared signers and Git credential protocols can serve unrelated clients.
        guard request.tool != .ssh, request.tool != .gpg,
              !(request.tool == .gh && evidence.arguments.contains("git-credential")) else { return nil }
        let denialOnly = Scope(client: evidence.target, read: nil)
        guard request.operation == .use, entry.task != .unavailable,
              evidence.launcherVerificationFailure == nil else { return denialOnly }
        if let aws {
            let words = AWSInvocation.words(evidence.arguments)
            if AWSInvocation.longLived(evidence.arguments, chain: aws) || words.first == "iam" ||
                (words.first == "sts" && !["assume-role", "get-caller-identity"].contains(words.dropFirst().first ?? "")) {
                return denialOnly
            }
        }
        return Scope(client: evidence.target, read: Read(
            evidence: evidence, key: request.key, gate: entry.gate, classification: request.classification,
            context: request.context, credential: request.credentialRevision,
            sessionDigest: session.map { SHA256.hash(data: $0) }, policy: entry.policyRevision,
            machine: entry.machineRevision, service: service, launchers: entry.launchers, task: entry.task,
            scripts: entry.script.processes, revisions: entry.script.revisions, aws: aws,
            destinations: destinations, redactsRedirects: redactsRedirects, scoped: entry.script.scoped))
    }

    private var denials: [ProcessExecution: ContinuousClock.Instant] = [:]
    private var approvals: [(Read, ContinuousClock.Instant)] = []
    private let lifetime: Duration = .seconds(300)

    func denies(_ client: ProcessExecution, now: ContinuousClock.Instant = .now) -> Bool {
        guard let end = denials[client] else { return false }
        return now < end
    }

    func allows(_ read: Read, now: ContinuousClock.Instant = .now) -> Bool {
        !denies(read.evidence.target, now: now) && approvals.contains { $0.1 > now && $0.0 == read }
    }

    mutating func deny(_ client: ProcessExecution, now: ContinuousClock.Instant = .now) {
        approvals.removeAll { $0.0.evidence.target == client }
        denials[client] = now + lifetime
    }

    mutating func approve(_ read: Read, now: ContinuousClock.Instant = .now) {
        guard !denies(read.evidence.target, now: now), !allows(read, now: now) else { return }
        if approvals.count >= 128 { approvals.removeFirst() }
        approvals.append((read, now + lifetime))
    }

    mutating func invalidate(_ gate: String) {
        approvals.removeAll { $0.0.gate == gate }
    }

    mutating func prune(now: ContinuousClock.Instant = .now) {
        denials = denials.filter { $0.value > now && (try? $0.key.validate()) != nil }
        approvals.removeAll { $0.1 <= now || (try? $0.0.evidence.target.validate()) == nil }
    }
}
