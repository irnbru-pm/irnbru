import CryptoKit
import Foundation
import IrnBruAuthorization

/// One explicit gh auth decision. Every step still goes through AuthorizationTransaction.
/// The signed CLI opens a separate XPC connection for each keyring operation.
struct GitHubAuthFlow {
    enum Command: String {
        case login, refresh, logout, `switch`

        var action: String {
            switch self {
            case .login: "Sign In"
            case .refresh: "Refresh"
            case .logout: "Sign Out"
            case .switch: "Switch Account"
            }
        }
    }

    struct Account: Hashable {
        let host: String
        let user: String
        var name: String { "@\(user) on \(host)" }
        var token: String { GitHubAccount.githubKey(service: host, account: user) }
        var renewable: String { GitHubAccount.githubKey(service: "_refreshable:" + host, account: user) }
        var alias: String { GitHubAccount.githubKey(service: host, account: "") }
        var keys: Set<String> { [token, renewable] }
    }

    struct Plan {
        let command: Command
        let current: Account
        let selected: Account
        let scopes: [String]
        let localOnly: Bool
        let successor: Account?
        var activation: Account { successor ?? selected }
        var keys: Set<String> { current.keys.union(selected.keys).union(activation.keys).union([current.alias]) }
        var title: String {
            switch command {
            case .login: "Sign in to GitHub?"
            case .refresh: "Refresh GitHub credentials?"
            case .logout: "Sign out of GitHub?"
            case .switch: "Switch GitHub accounts?"
            }
        }
        var explanation: String {
            let effect = switch command {
            case .login, .refresh: "Read and replace credentials for \(current.name), remove the old token format and update the host default."
            case .logout:
                "Read credentials for \(current.name) and remove @\(selected.user)’s local credentials."
                    + (localOnly ? " Skip token revocation." : " gh may read and revoke @\(selected.user)’s token on GitHub.")
                    + (successor.map { " Read @\($0.user)’s credentials and make that account active." } ?? (current == selected ? " Clear the host default." : ""))
            case .switch: "Read credentials for \(current.name) and @\(selected.user), then make @\(selected.user) active."
            }
            let scope = scopes.isEmpty ? "" : " Scope changes: " + scopes.joined(separator: ", ") + "."
            return effect + scope + " Only this running command, for up to five minutes."
        }

        // Accept only literal builtins and reviewed options. Neither request
        // descriptions nor aliases establish account identity.
        init?(_ request: CredentialRequest, labels: [String: Set<GitHubAccount>]) {
            let args = request.evidence.arguments
            guard request.tool == .gh, args.count >= 2, args[0] == "auth",
                  let command = Command(rawValue: args[1]) else { return nil }
            self.command = command
            var host: String?, user: String?, changes: [String] = []
            var skipRevocation = false
            var rest = args.dropFirst(2)
            while let flag = rest.popFirst() {
                switch flag {
                case "-h", "--hostname":
                    guard host == nil, let value = rest.popFirst(), value.wholeMatch(of: /[a-zA-Z0-9.-]+/) != nil else { return nil }
                    host = value.lowercased()
                case "-u", "--user":
                    guard command == .logout || command == .switch, user == nil,
                          let value = rest.popFirst(), value.wholeMatch(of: /[a-zA-Z0-9_-]{1,100}/) != nil else { return nil }
                    user = value
                case "-s", "--scopes", "-r", "--remove-scopes":
                    guard command == .login || command == .refresh, let value = rest.popFirst(),
                          value.wholeMatch(of: /[a-zA-Z0-9_:,.-]{1,512}/) != nil else { return nil }
                    changes.append((flag == "-r" || flag == "--remove-scopes" ? "remove " : "request ") + value)
                case "--no-revoke":
                    guard command == .logout else { return nil }
                    skipRevocation = true
                case "--reset-scopes": changes.append("reset scopes")
                case "-p", "--git-protocol":
                    guard let value = rest.popFirst(), ["ssh", "https"].contains(value) else { return nil }
                case "--web", "-w", "--with-token", "--skip-ssh-key", "--clipboard", "-c", "--expiring": break
                default: return nil
                }
            }
            localOnly = skipRevocation
            scopes = changes
            let key = request.key
            if let entries = labels[key] {
                guard entries.count == 1, let identity = entries.first, let login = identity.login else { return nil }
                current = Account(host: identity.host, user: login)
            } else {
                // On first login hosts.yml is written only after the keyring.
                // Bind a new slot by its exact storage key, never a prefix grant.
                guard command == .login, request.operation == .save, request.credentialRevision == nil else { return nil }
                let domain = host ?? "github.com"
                let prefix = GitHubAccount.githubKey(service: domain, account: "") + "_"
                let regular = key.hasPrefix("GH_TOKEN_REFRESHABLE_") ? "GH_TOKEN_" + key.dropFirst("GH_TOKEN_REFRESHABLE_".count) : key
                guard regular.hasPrefix(prefix) else { return nil }
                let suffix = String(regular.dropFirst(prefix.count))
                guard suffix.wholeMatch(of: /[A-Z0-9_]{1,100}/) != nil else { return nil }
                current = Account(host: domain, user: suffix)
            }
            guard host == nil || host == current.host.lowercased(), current.keys.contains(key) else { return nil }
            let source = current
            let others = Set(labels.values.flatMap { $0 }.compactMap { identity -> Account? in
                guard identity.host == source.host, let name = identity.login, name != source.user else { return nil }
                return Account(host: identity.host, user: name)
            })
            if let user, user.lowercased() != current.user.lowercased() {
                guard let other = others.first(where: { $0.user.lowercased() == user.lowercased() }) else { return nil }
                selected = other
            } else if command == .switch {
                guard user == nil, others.count == 1, let other = others.first else { return nil }
                selected = other
            } else {
                selected = current
            }
            successor = command == .logout && current == selected && others.count == 1 ? others.first : nil
            for slot in keys {
                if let entries = labels[slot] {
                    guard entries.count == 1, let identity = entries.first, identity.host == current.host,
                          slot == current.alias ? identity.login == nil : (identity.login == current.user || identity.login == selected.user || identity.login == successor?.user)
                    else { return nil }
                }
            }
        }
    }

    enum Phase: Equatable {
        case initial
        case removeAlternate(String)
        case removeToken
        case clearDefault
        case activate
        case copyDefault(SHA256.Digest)
        case complete
    }

    let id: UUID
    let plan: Plan
    var evidence: ExecutionEvidence
    let task: AgentTaskIdentity
    let machine: UUID?
    let policies: [String: UUID]
    var revisions: [String: UUID?]
    var phase = Phase.initial
    var deadline: ContinuousClock.Instant?

    // Match the pinned gh AuthConfig.login, Logout and setActiveCredential.
    // A default copy must contain exactly the token just released to this process.
    func next(_ operation: CredentialOperation, key: String, proposed: String?) -> Phase? {
        let a = plan.current, b = plan.selected
        switch phase {
        case .initial:
            if operation == .use, a.keys.contains(key) { return .initial }
            switch plan.command {
            case .login, .refresh:
                guard operation == .save, a.keys.contains(key) else { return nil }
                return .removeAlternate(key == a.token ? a.renewable : a.token)
            case .logout:
                if !plan.localOnly, operation == .use, b.keys.contains(key) { return .initial }
                guard operation == .delete, key == b.renewable else { return nil }
                return .removeToken
            case .switch:
                return operation == .delete && key == a.alias ? .activate : nil
            }
        case .removeAlternate(let alternate):
            return operation == .delete && key == alternate ? .clearDefault : nil
        case .removeToken:
            guard operation == .delete, key == b.token else { return nil }
            return a == b ? .clearDefault : .complete
        case .clearDefault:
            guard operation == .delete, key == a.alias else { return nil }
            return plan.command == .logout && plan.successor == nil ? .complete : .activate
        case .activate:
            guard operation == .use, plan.activation.keys.contains(key) else { return nil }
            // The digest is filled from the successful read, never from a proposal.
            return .complete
        case .copyDefault(let digest):
            guard operation == .save, key == a.alias, let proposed,
                  SHA256.hash(data: Data(proposed.utf8)) == digest else { return nil }
            return .complete
        case .complete: return nil
        }
    }

    mutating func advance(to next: Phase, key: String, value: String?, revision: UUID?) {
        revisions.updateValue(revision, forKey: key)
        if phase == .activate, key == plan.activation.token, let value {
            phase = .copyDefault(SHA256.hash(data: Data(value.utf8)))
        } else { phase = next }
    }
}

extension GitHubAuthFlow {
    @MainActor func matches(_ entry: ToolApprovals.Pending, now: ContinuousClock.Instant = .now) -> Bool {
        guard let deadline, now < deadline else { return false }
        return evidence == entry.request.evidence && task == entry.task && machine == entry.machineRevision
            && policies[entry.gate] == entry.policyRevision && revisions[entry.request.key] == .some(entry.request.credentialRevision)
    }
}
