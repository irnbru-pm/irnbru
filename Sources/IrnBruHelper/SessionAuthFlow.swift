import CryptoKit
import Foundation
import IrnBruAuthorization

/// One explicit sign-in or sign-out. Only the original record may be read,
/// followed by one matching mutation. The OAuth adapter still compares the
/// caller's expected value and rechecks the store at fulfillment.
struct SessionAuthFlow {
    enum Action: Equatable {
        case signIn, signOut, revoke

        var button: String {
            switch self {
            case .signIn: "Sign In"
            case .signOut: "Sign Out"
            case .revoke: "Revoke"
            }
        }

        var mutation: CredentialOperation { self == .signIn ? .save : .delete }

        // Deliberately exclude bulk operations, aliases, token arguments,
        // alternate endpoints and ordinary commands that may rotate tokens.
        static func parse(_ tool: CredentialTool, _ args: [String], profile: String) -> Self? {
            var words = args
            func stripProfile(_ flag: String) -> Bool {
                if let i = words.firstIndex(of: flag) {
                    guard i + 1 < words.count, words[i + 1] == profile else { return false }
                    words.removeSubrange(i...(i + 1))
                }
                return true
            }
            switch tool {
            case .doctl:
                guard stripProfile("--context") else { return nil }
                if words == ["auth", "remove"], args.contains("--context") { return .signOut }
                if words == ["auth", "login"] || words == ["auth", "init"] { return .signIn }
            case .gcloud:
                guard !profile.hasPrefix("-") else { return nil }
                if words.last == "--no-launch-browser", words.starts(with: ["auth", "login"]) { words.removeLast() }
                if words == ["auth", "login"] || words == ["auth", "login", profile] { return .signIn }
                if words == ["auth", "revoke"] || words == ["auth", "revoke", profile] { return .revoke }
            case .cf:
                if words == ["auth", "create", profile] { return .signIn }
                if words == ["auth", "delete", profile] { return .signOut }
                guard stripProfile("--profile") else { return nil }
                if words == ["auth", "login"] { return .signIn }
                if words == ["auth", "logout"] { return .signOut }
            case .railway, .supabase, .vercel:
                if tool == .supabase {
                    guard stripProfile("--profile") else { return nil }
                    if words == ["logout", "--yes"] { return .signOut }
                    if words == ["login", "--no-browser"] { return .signIn }
                }
                if tool == .railway, words == ["login", "--browserless"] { return .signIn }
                if words == ["login"] { return .signIn }
                if words == ["logout"] { return .signOut }
            default: break
            }
            return nil
        }
    }

    struct Binding: Equatable {
        var evidence: ExecutionEvidence
        let gate: String
        let task: AgentTaskIdentity
        let policy: UUID
        let machine: UUID?
        let key: String
        let context: String
        var original: SHA256.Digest?
    }

    let id: UUID
    let action: Action
    let profile: String
    let tool: CredentialTool
    var binding: Binding
    var deadline: ContinuousClock.Instant?
    private(set) var verifyingChange = false

    // Railway reloads its configuration after replacing the session. Permit
    // repeated reads of exactly our own result, never a second mutation.
    mutating func advance(_ request: CredentialRequest) -> Bool {
        if verifyingChange { return action == .signIn }
        if request.operation == .use { return true }
        guard tool == .railway else { return false }
        verifyingChange = true
        binding.original = request.proposedValue.map { SHA256.hash(data: Data($0.utf8)) }
        return true
    }

    var title: String {
        switch action {
        case .signIn: "Sign in to \(tool.title)?"
        case .signOut: "Sign out of \(tool.title)?"
        case .revoke: "Revoke \(tool.title) credentials?"
        }
    }

    var explanation: String {
        let effect = switch action {
        case .signIn: "Read the current login and save its replacement."
        case .signOut: "Read the current login and remove it from IrnBru. The CLI may also revoke it remotely."
        case .revoke: "Use the login to request revocation from Google and remove it from IrnBru."
        }
        return binding.context + "\n" + effect + " Only this command, for up to five minutes."
    }

    @MainActor init?(_ entry: ToolApprovals.Pending, session: Data?) {
        let r = entry.request
        let profile: String?
        switch r.tool {
        case .gcloud: profile = GcloudContext.account(forKey: r.key)
        case .cf: profile = CloudflareContext.profile(forKey: r.key)
        case .doctl, .railway, .supabase, .vercel: profile = CloudSessionContext.profile(forKey: r.key)
        default: return nil
        }
        guard let profile, let action = Action.parse(r.tool, r.evidence.arguments, profile: profile) else { return nil }
        self.id = r.id
        self.action = action
        self.profile = profile
        tool = r.tool
        binding = Binding(evidence: r.evidence, gate: entry.gate, task: entry.task, policy: entry.policyRevision,
                          machine: entry.machineRevision, key: r.key, context: r.context,
                          original: session.map { SHA256.hash(data: $0) })
    }

    func accepts(_ step: Self, operation: CredentialOperation, now: ContinuousClock.Instant = .now) -> Bool {
        guard let deadline, now < deadline else { return false }
        return binding == step.binding && action == step.action && tool == step.tool
            && (operation == .use || (!verifyingChange && operation == action.mutation))
    }
}
