import Foundation

public enum CredentialTool: String, CaseIterable, Sendable {
    case keyring, gh, aws, az, doctl, fly, cf, gcloud, ssh, gpg, vercel, firebase, hog, supabase, railway

    public var usesCloudSession: Bool { [.az, .doctl, .vercel, .firebase, .hog, .supabase, .railway].contains(self) }

    public var title: String {
        switch self {
        case .keyring: "Keyring"
        case .gh: "GitHub CLI"
        case .aws: "AWS CLI"
        case .cf: "Cloudflare CLI"
        case .fly: "flyctl"
        case .az: "Azure CLI"
        case .vercel: "Vercel CLI"
        case .firebase: "Firebase CLI"
        case .hog: "PostHog CLI"
        case .supabase: "Supabase CLI"
        case .railway: "Railway CLI"
        case .doctl: "doctl"
        case .gcloud: "Google Cloud CLI"
        case .ssh: "SSH Agent"
        case .gpg: "GPG Signing"
        }
    }

    public var packageName: String? {
        switch self {
        case .keyring, .gh, .gcloud, .cf, .az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly: rawValue
        case .aws: "awscli"
        case .ssh, .gpg: nil
        }
    }

}

public enum CredentialOperation: String, Codable, Sendable { case use, save, delete }

public struct CredentialRequest: Identifiable, Equatable, Sendable {
    public let context: String
    public let tool: CredentialTool
    public let id: UUID
    public let operation: CredentialOperation
    public let key: String
    public let credentialRevision: UUID?
    public let evidence: ExecutionEvidence
    public let classification: SecretGateRequestClassification
    public let proposedValue: String?

    public let gitSSH: GitSSHOperation?
    public private(set) var safeFlyCommand: String?
    package private(set) var awsProfileDisplayName: String?

    /// A reviewed command path suitable for the error channel and in-memory history.
    /// Keep arbitrary arguments, credential values, and resource names out of both.
    var diagnosticCommand: String? {
        let args = evidence.arguments
        let policy: CloudCommandPolicy
        switch tool {
        case .aws: return AWSInvocation.diagnosticCommand(args)
        case .gh: return ghDiagnosticCommand(args)
        case .az: policy = .azure
        case .doctl: policy = .digitalOcean
        case .vercel: policy = .vercel
        case .firebase: policy = .firebase
        case .hog: policy = .hog
        case .supabase: policy = .supabase
        case .railway: policy = .railway
        case .cf: policy = .cloudflare
        case .gcloud: policy = .google
        case .fly:
            if let safeFlyCommand { return safeFlyCommand }
            policy = .fly
        case .ssh: return gitSSH?.title ?? "SSH authentication"
        case .gpg: return "GPG signing"
        case .keyring: return "keyring " + operation.rawValue
        }
        return policy.diagnosticCommand(args, executable: tool == .fly ? "flyctl" : tool.rawValue)
    }

    package var classificationExplanation: String {
        let command = diagnosticCommand
        let subject = command.map { "“" + $0 + "”" } ?? "this " + tool.title + " request"
        if operation != .use { return "The request would " + operation.rawValue + " a credential." }
        switch classification {
        case .unknown:
            if tool == .gh, let explanation = ghAPIReviewExplanation(evidence.arguments) { return explanation }
            if tool == .aws, let issue = AWSInvocation.optionReviewIssue(evidence.arguments, command: AWSInvocation.words(evidence.arguments)) {
                return "IrnBru could not classify " + subject + ". " + issue
            }
            if command != nil {
                return "IrnBru recognizes " + subject + ", but this invocation does not match a reviewed argument pattern."
            }
            return "IrnBru could not identify a reviewed command in this " + tool.title + " invocation."
        case .readOnly: return "IrnBru classified " + subject + " as read-only."
        case .localWrite: return "IrnBru classified " + subject + " as a local write."
        case .mutating: return "IrnBru classified " + subject + " as a write."
        case .secretDump: return "IrnBru classified " + subject + " as elevated credential use or disclosure."
        case .update: return "IrnBru classified " + subject + " as an update."
        }
    }

    public init(operation: CredentialOperation, key: String, credentialRevision: UUID?, evidence: ExecutionEvidence, proposedValue: String? = nil, tool: CredentialTool = .gh, awsChain: AWSProfileChain? = nil, gcloudContext: GcloudContext? = nil, cfContext: CloudflareContext? = nil, flyContext: FlyContext? = nil, cloudContext: CloudSessionContext? = nil, gitSSH: GitSSHOperation? = nil, sshContext: String? = nil, redactsGitHubRedirects: Bool = false) throws {
        self.gitSSH = gitSSH
        let keyringEntry = tool == .keyring ? KeyringEntry(key: key) : nil
        guard (tool == .keyring ? keyringEntry != nil : tool == .gh ? key.hasPrefix("GH_TOKEN_") : tool == .aws ? AWSProfiles.name(forKey: key) != nil : tool.usesCloudSession ? (try cloudContext?.key(for: tool)) == key : tool == .fly ? flyContext?.key == key : tool == .cf ? cfContext?.key == key : tool == .gcloud ? gcloudContext != nil : tool == .gpg ? GPGConfiguration.slot(forAccount: key) != nil : (key == sshCredentialSecretName || key.hasPrefix(sshCredentialSecretName + "_"))), key.count <= 512,
              tool == .keyring || key.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 95 || (tool == .ssh && $0 == 45) }),
              (operation == .save) == (proposedValue != nil),
              proposedValue.map({ !$0.isEmpty && $0.utf8.count <= 64 * 1024 && !$0.contains("\0") }) ?? true else {
            throw AuthorizationFailure("Invalid credential request.")
        }
        if tool == .aws {
            guard let chain = awsChain, operation == .use,
                  key == (try AWSProfiles.key(chain.profiles[0].name)) else {
                throw AuthorizationFailure("AWS credential does not match its source profile.")
            }
            let source = chain.profiles[0].name
            let selected = chain.selected.name
            awsProfileDisplayName = selected == source ? selected : "\(selected) (source: \(source))"
        }
        guard gitSSH == nil || tool == .ssh else { throw AuthorizationFailure("Git transport requires an SSH key gate.") }
        guard tool != .ssh || (operation == .use && evidence.kind == .sshClient && sshContext != nil) else { throw AuthorizationFailure("Invalid SSH signing request.") }
        guard tool != .gpg || (operation == .use && evidence.kind == .gpg && sshContext != nil && isGPGSigningInvocation(evidence.arguments)) else { throw AuthorizationFailure("Invalid GPG signing request.") }
        if tool == .keyring {
            guard evidence.kind == .keyring, let keyringEntry, keyringEntry.matches(operation, arguments: evidence.arguments) else {
                throw AuthorizationFailure("Keyring entry or operation differs from the signed invocation.")
            }
            context = "Keyring entry: " + keyringEntry.key
        } else if tool.usesCloudSession {
            guard let cloudContext, evidence.kind == ManagedTarget(rawValue: tool.rawValue) else { throw AuthorizationFailure("Cloud credential identity mismatch.") }
            switch tool {
            case .az: context = "AzureCloud user cache (all signed-in accounts and tenants)"
            case .doctl: context = "DigitalOcean context: " + cloudContext.profile
            default: context = tool.title + " profile: " + cloudContext.profile
            }
        } else if tool == .fly {
            guard evidence.kind == .fly, let flyContext else { throw AuthorizationFailure("Missing Fly app context.") }
            try flyContext.validate(operation, arguments: evidence.arguments)
            context = flyContext.app.map { "Fly app: " + $0 } ?? "Fly.io login session"
            if let path = flyContext.command, ["flyctl auth login", "flyctl auth signup", "flyctl secrets set"].contains(path) {
                safeFlyCommand = path
            }
        } else if tool == .cf {
            guard evidence.kind == .cf, let cfContext else { throw AuthorizationFailure("Missing Cloudflare execution context.") }
            try cfContext.validate(arguments: evidence.arguments)
            context = "Profile: \(cfContext.profile)\nCommand: cf \(cfContext.operation)" +
                (cfContext.account.isEmpty ? "" : "\nAccount: " + cfContext.account) +
                (cfContext.zone.isEmpty ? "" : "\nZone: " + cfContext.zone)
        } else if tool == .gcloud {
            guard evidence.kind == .gcloud, let gcloudContext else { throw AuthorizationFailure("Missing gcloud execution context.") }
            try gcloudContext.validate(key: key)
            context = "Account: \(gcloudContext.account)\nProject: \(gcloudContext.project ?? "default")\nBilling project: \(gcloudContext.billing_project ?? "default")"
        } else if let sshContext { context = sshContext }
        else if let chain = awsChain {
            let consoleContext = chain.consoleLogin ? "AWS console sign-in for profile " + chain.profiles[0].name + ".\n" : ""
            context = consoleContext + (chain.sso.map { "IAM Identity Center: \($0.sessionName)\nPortal: \($0.startURL)\nAccount: \($0.accountID) · Role: \($0.roleName)\nSSO tokens stay in IrnBru; only temporary role credentials are released.\n" } ?? "") + "Selected AWS profile: \(chain.selected.name)\nSTS region: \(chain.region)\nRole chain: \(chain.profiles.map { $0.roleARN ?? $0.name }.joined(separator: " → "))\n" + (AWSInvocation.longLived(evidence.arguments, chain: chain) ? "This operation receives the original long-lived AWS access keys with all their IAM permissions." : "AWS receives temporary credentials scoped by AWS IAM and the selected role; authorization does not constrain their later use inside AWS CLI.")
        } else { context = "" }
        self.tool = tool
        id = UUID(); self.operation = operation; self.key = key
        self.credentialRevision = credentialRevision; self.evidence = evidence
        self.proposedValue = proposedValue
        if operation != .use { classification = .unknown }
        else if tool == .keyring { classification = .secretDump }
        else if tool.usesCloudSession { classification = CloudSessionContext.classify(evidence.arguments, tool: tool) }
        else if tool == .fly { classification = flyContext?.classify(evidence.arguments) ?? .unknown }
        else if tool == .cf { classification = CloudCommandPolicy.cloudflare.classify(evidence.arguments) }
        else if tool == .gcloud { classification = GcloudContext.classification(evidence.arguments) }
        else if tool == .gpg { classification = .localWrite }
        else if tool == .ssh { classification = .mutating }
        else if tool == .gh { classification = ghRequestClassification(evidence.arguments, redactsRedirects: redactsGitHubRedirects) }
        else {
            guard let awsChain else { throw AuthorizationFailure("Missing AWS profile context.") }
            classification = AWSInvocation.classification(evidence.arguments, chain: awsChain)
        }
    }


}

public enum ApprovalAction: String, Codable, Sendable { case allow, allowOnce, allowTimed, deny, denyTwoMinutes, configureAndAllow }

// All callers use one ledger on the authorization actor. Taking a request consumes
// the decision slot before authentication or fulfillment can suspend execution.
public struct RequestLedger: Sendable {
    private var entries: [UUID: CredentialRequest] = [:]
    public init() {}
    public mutating func insert(_ request: CredentialRequest) throws {
        guard entries.count < 64, entries[request.id] == nil else { throw AuthorizationFailure("Too many pending requests.") }
        entries[request.id] = request
    }
    public mutating func take(_ id: UUID) throws -> CredentialRequest {
        guard let request = entries.removeValue(forKey: id) else {
            throw AuthorizationFailure("The approval request is no longer pending.")
        }
        return request
    }
    public mutating func cancel(_ id: UUID) { entries.removeValue(forKey: id) }
    public var requests: [CredentialRequest] { Array(entries.values) }
}
