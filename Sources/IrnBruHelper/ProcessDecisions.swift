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
        fileprivate(set) var classification: SecretGateRequestClassification
        let context: String
        fileprivate(set) var credential: UUID?
        fileprivate(set) var sessionDigest: SHA256.Digest?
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
        var change: Read?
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
        guard request.operation == .use || request.operation == .save, entry.task != .unavailable,
              evidence.launcherVerificationFailure == nil else { return denialOnly }
        if let aws {
            let words = AWSInvocation.words(evidence.arguments)
            if AWSInvocation.longLived(evidence.arguments, chain: aws) || words.first == "iam" ||
                (words.first == "sts" && !["assume-role", "get-caller-identity"].contains(words.dropFirst().first ?? "")) {
                return denialOnly
            }
        }
        let identity = Read(
            evidence: evidence, key: request.key, gate: entry.gate, classification: request.classification,
            context: request.context, credential: request.credentialRevision,
            sessionDigest: session.map { SHA256.hash(data: $0) }, policy: entry.policyRevision,
            machine: entry.machineRevision, service: service, launchers: entry.launchers, task: entry.task,
            scripts: entry.script.processes, revisions: entry.script.revisions, aws: aws,
            destinations: destinations, redactsRedirects: redactsRedirects, scoped: entry.script.scoped)
        if request.operation == .save { return Scope(client: evidence.target, read: nil, change: identity) }
        return Scope(client: evidence.target, read: identity)
    }

    private var renewals: [CredentialRenewal] = []

    mutating func released(_ read: Read, original: SHA256.Digest, now: ContinuousClock.Instant = .now) {
        renewals.removeAll { $0.read.key == read.key && $0.read.evidence.target == read.evidence.target }
        if renewals.count >= 128 { renewals.removeFirst() }
        renewals.append(CredentialRenewal(read: read, original: original, deadline: now + lifetime))
    }

    mutating func endRenewals() { renewals.removeAll() }

    mutating func takeRenewal(_ change: Read, now: ContinuousClock.Instant = .now) -> CredentialRenewal? {
        guard let index = renewals.firstIndex(where: {
            $0.read.evidence.target == change.evidence.target && $0.read.key == change.key
        }) else { return nil }
        let release = renewals.remove(at: index)
        // A mutation carries no command classification. Use the one from the
        // verified read only after requiring the rest of its scope to match.
        var candidate = change
        candidate.classification = release.read.classification
        guard now < release.deadline, candidate == release.read else { return nil }
        return release
    }

    mutating func renewed(_ release: CredentialRenewal, revision: UUID?, value: String) {
        var next = release.read
        next.credential = revision
        if next.sessionDigest != nil { next.sessionDigest = SHA256.hash(data: Data(value.utf8)) }
        if approvals.count >= 128 { approvals.removeFirst() }
        approvals.append((next, release.deadline))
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
        renewals.removeAll { $0.read.evidence.target == client }
        approvals.removeAll { $0.0.evidence.target == client }
        denials[client] = now + lifetime
    }

    mutating func approve(_ read: Read, now: ContinuousClock.Instant = .now) {
        guard !denies(read.evidence.target, now: now), !allows(read, now: now) else { return }
        if approvals.count >= 128 { approvals.removeFirst() }
        approvals.append((read, now + lifetime))
    }

    mutating func invalidate(_ gate: String) {
        renewals.removeAll { $0.read.gate == gate }
        approvals.removeAll { $0.0.gate == gate }
    }

    mutating func prune(now: ContinuousClock.Instant = .now) {
        renewals.removeAll { $0.deadline <= now || (try? $0.read.evidence.target.validate()) == nil }
        denials = denials.filter { $0.value > now && (try? $0.key.validate()) != nil }
        approvals.removeAll { $0.1 <= now || (try? $0.0.evidence.target.validate()) == nil }
    }
}
