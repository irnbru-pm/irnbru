import Foundation

public enum CredentialTool: String, Sendable { case gh, aws, ssh, gpg
    public var title: String { self == .gh ? "GitHub CLI" : self == .aws ? "AWS CLI" : self == .ssh ? "SSH Agent" : "GPG Signing" }
}

public enum CredentialOperation: String, Codable, Sendable { case use, save, delete }

public struct CredentialRequest: Identifiable, Equatable, Sendable {
    public let context: String
    public let tool: CredentialTool
    public let id: UUID
    public let operation: CredentialOperation
    public private(set) var key: String
    public private(set) var credentialRevision: UUID?
    public let evidence: ExecutionEvidence
    public let classification: SecretGateRequestClassification
    public let proposedValue: String?

    public init(operation: CredentialOperation, key: String, credentialRevision: UUID?, evidence: ExecutionEvidence, proposedValue: String? = nil, tool: CredentialTool = .gh, awsChain: AWSProfileChain? = nil, sshContext: String? = nil) throws {
        guard (tool == .gh ? key.hasPrefix("GH_TOKEN_") : tool == .aws ? AWSProfiles.name(forKey: key) != nil : tool == .gpg ? GPGConfiguration.slot(forAccount: key) != nil : (key == sshCredentialSecretName || key.hasPrefix(sshCredentialSecretName + "_"))), key.count <= 512,
              key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || (tool == .ssh && $0 == 45) }),
              (operation == .save) == (proposedValue != nil),
              proposedValue.map({ !$0.isEmpty && $0.utf8.count <= 64 * 1024 && !$0.contains("\0") }) ?? true else {
            throw AuthorizationFailure("Invalid GitHub credential request.")
        }
        if tool == .aws {
            guard let chain = awsChain, operation == .use,
                  key == (try AWSProfiles.key(chain.profiles[0].name)) else {
                throw AuthorizationFailure("AWS credential does not match its source profile.")
            }
        }
        guard tool != .ssh || (operation == .use && evidence.kind == .sshClient && sshContext != nil) else { throw AuthorizationFailure("Invalid SSH signing request.") }
        guard tool != .gpg || (operation == .use && evidence.kind == .gpg && sshContext != nil && isGPGSigningInvocation(evidence.arguments)) else { throw AuthorizationFailure("Invalid GPG signing request.") }
        if let sshContext { context = sshContext }
        else if let chain = awsChain {
            let consoleContext = chain.consoleLogin ? "AWS console sign-in for profile " + chain.profiles[0].name + ".\n" : ""
            context = consoleContext + (chain.sso.map { "IAM Identity Center: \($0.sessionName)\nPortal: \($0.startURL)\nAccount: \($0.accountID) · Role: \($0.roleName)\nSSO tokens stay in IrnBru; only temporary role credentials are released.\n" } ?? "") + "Selected AWS profile: \(chain.selected.name)\nSTS region: \(chain.region)\nRole chain: \(chain.profiles.map { $0.roleARN ?? $0.name }.joined(separator: " → "))\n" + (AWSInvocation.longLived(evidence.arguments, chain: chain) ? "This operation receives the original long-lived AWS access keys with all their IAM permissions." : "AWS receives temporary credentials scoped by AWS IAM and the selected role; authorization does not constrain their later use inside AWS CLI.")
        } else { context = "" }
        self.tool = tool
        id = UUID(); self.operation = operation; self.key = key
        self.credentialRevision = credentialRevision; self.evidence = evidence
        self.proposedValue = proposedValue
        if operation != .use { classification = .unknown }
        else if tool == .gpg { classification = .localWrite }
        else if tool == .ssh { classification = .mutating }
        else if tool == .gh { classification = ghRequestClassification(evidence.arguments) }
        else {
            guard let awsChain else { throw AuthorizationFailure("Missing AWS profile context.") }
            classification = AWSInvocation.classification(evidence.arguments, chain: awsChain)
        }
    }
    public func selectingGPGKey(slot: Int, revision: UUID) throws -> Self {
        guard tool == .gpg, operation == .use, slot > 0 else { throw AuthorizationFailure("Invalid signing key selection.") }
        var selected = self
        selected.key = GPGConfiguration.account(slot)
        selected.credentialRevision = revision
        return selected
    }

}

public enum ApprovalAction: String, Codable, Sendable { case allow, deny, allowTenMinutes, denyTwoMinutes, configureAndAllow }

// All callers use one ledger on the authorization actor. Taking a request consumes
// the decision slot before authentication or fulfillment can suspend execution.
public struct RequestLedger: Sendable {
    private struct Entry: Sendable { let request: CredentialRequest; let deadline: ContinuousClock.Instant }
    private var entries: [UUID: Entry] = [:]
    public init() {}
    public mutating func insert(_ request: CredentialRequest, now: ContinuousClock.Instant = .now) throws {
        guard entries.count < 64, entries[request.id] == nil else { throw AuthorizationFailure("Too many pending requests.") }
        entries[request.id] = Entry(request: request, deadline: now.advanced(by: .seconds(300)))
    }
    public mutating func take(_ id: UUID, now: ContinuousClock.Instant = .now) throws -> CredentialRequest {
        guard let entry = entries.removeValue(forKey: id), now < entry.deadline else {
            throw AuthorizationFailure("The approval request expired or was already resolved.")
        }
        return entry.request
    }
    public mutating func cancel(_ id: UUID) { entries.removeValue(forKey: id) }
    public var requests: [CredentialRequest] { entries.values.map(\.request) }
}
