// Ported from av4 main.swift; preserve classification semantics.
import Foundation

private func ghRequestIsSecretDump(_ args: [String]) -> Bool {
    let words = ghCommandWords(args)
    guard words.count >= 2, words[0] == "auth" else { return false }
    return words[1] == "token"
        // Only get currently reads a token. Treat any credential request through
        // this helper as disclosure, including future protocol operations.
        || words[1] == "git-credential"
        || (words[1] == "status" && words.dropFirst(2).contains {
            $0 == "--show-token" || $0.hasPrefix("--show-token=")
        })
}

private func ghRequestIsReadOnly(_ args: [String]) -> Bool {
    let words = ghCommandWords(args)
    guard let firstWord = words.first else { return false }
    let command = ghCanonicalCommand(firstWord)
    if words.contains("--show-token") { return false }
    if ["alias", "extension", "config", "skill"].contains(command) { return false }
    if ["status", "browse"].contains(command) { return true }
    guard words.count >= 2 else { return false }
    let subcommand = words[1]
    switch command {
    case "search":
        return ["code", "commits", "issues", "prs", "repos"].contains(subcommand)
    case "auth":
        return subcommand == "status"
    case "repo":
        return subcommand == "view" || ghSubcommandIsList(subcommand)
    case "issue":
        return ["view", "status"].contains(subcommand) || ghSubcommandIsList(subcommand)
    case "pr":
        return ["view", "status", "checks", "diff"].contains(subcommand) || ghSubcommandIsList(subcommand)
    case "run":
        return subcommand == "view" || ghSubcommandIsList(subcommand)
    case "workflow":
        return subcommand == "view" || ghSubcommandIsList(subcommand)
    case "release":
        return subcommand == "view" || ghSubcommandIsList(subcommand)
    case "gist":
        return subcommand == "view" || ghSubcommandIsList(subcommand)
    case "cache", "secret", "variable", "ruleset", "org", "label", "gpg-key", "ssh-key":
        return ghSubcommandIsList(subcommand) || (command == "ruleset" && subcommand == "view")
    case "attestation":
        return ["verify", "trusted-root"].contains(subcommand)
    case "agent-task":
        return ["view", "list"].contains(subcommand)
    default:
        return false
    }
}

public func ghRequestClassification(_ args: [String]) -> SecretGateRequestClassification {
    if ghRequestIsSecretDump(args) { return .secretDump }
    if ghRequestIsReadOnly(args) { return .readOnly }
    if ghRequestIsLocalWrite(args) { return .localWrite }
    let words = ghCommandWords(args)
    guard let command = words.first.map(ghCanonicalCommand) else { return .unknown }
    if command == "api" { return ghApiRequestClassification(Array(words.dropFirst())) }
    guard words.count >= 2,
          ghWriteCommands[command]?.contains(words[1]) == true
    else { return .unknown }
    return .mutating
}

// Reviewed against automic-vault/gh-cli f192b2530444b0ddec92f4063ac4315d13d2b354.
// Only builtin runnable commands belong here: gh expands user aliases in-process
// while its keyring bridge still submits the original argv. Unknown commands
// and parsing failures must never inherit Write Access (or Full Access).
private let ghWriteCommands: [String: Set<String>] = [
    "auth": ["login", "logout", "refresh", "setup-git", "switch"],
    "repo": ["archive", "create", "new", "delete", "edit", "fork", "rename", "set-default", "sync", "unarchive"],
    "issue": ["close", "comment", "create", "new", "delete", "develop", "edit", "lock", "pin", "reopen", "transfer", "unlock", "unpin"],
    "pr": ["close", "comment", "create", "new", "edit", "lock", "merge", "ready", "reopen", "revert", "review", "unlock", "update-branch"],
    "run": ["cancel", "delete", "rerun", "watch"],
    "workflow": ["disable", "enable", "run"],
    "release": ["create", "new", "delete", "delete-asset", "edit", "upload", "verify", "verify-asset"],
    "gist": ["create", "new", "delete", "edit", "rename"],
    "cache": ["delete"],
    "secret": ["delete", "remove", "set"],
    "variable": ["delete", "remove", "get", "set"],
    "label": ["clone", "create", "delete", "edit"],
    "gpg-key": ["add", "delete"],
    "ssh-key": ["add", "delete"],
    "agent-task": ["create"],
    "project": ["close", "copy", "create", "delete", "edit", "field-create", "field-delete", "field-list", "item-add", "item-archive", "item-create", "item-delete", "item-edit", "item-list", "link", "list", "ls", "mark-template", "unlink", "view"],
    "codespace": ["code", "cp", "create", "delete", "edit", "jupyter", "list", "ls", "logs", "ports", "rebuild", "ssh", "stop", "view"],
]

private func ghRequestIsLocalWrite(_ args: [String]) -> Bool {
    let words = ghCommandWords(args)
    guard words.count >= 2 else { return false }
    let command = ghCanonicalCommand(words[0])
    let subcommand = words[1]
    switch command {
    case "repo":
        return subcommand == "clone"
    case "pr":
        return ["checkout", "co"].contains(subcommand)
    case "gist":
        return subcommand == "clone"
    case "run", "release", "attestation":
        return subcommand == "download"
    default:
        return false
    }
}

private func ghCanonicalCommand(_ command: String) -> String {
    switch command {
    case "cs":
        return "codespace"
    case "agent-tasks", "agent", "agents":
        return "agent-task"
    case "at":
        return "attestation"
    case "rs":
        return "ruleset"
    default:
        return command
    }
}

private func ghSubcommandIsList(_ subcommand: String) -> Bool {
    subcommand == "list" || subcommand == "ls"
}

private func ghApiRequestClassification(_ args: [String]) -> SecretGateRequestClassification {
    var index = 0
    var endpoints: [String] = []
    var method: String?
    var hasFields = false
    var graphQLArguments = GhGraphQLArguments()
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--":
            return .unknown
        case "-X", "--method":
            guard method == nil, index + 1 < args.count else { return .unknown }
            method = args[index + 1].uppercased()
            index += 2
        case "-f", "--raw-field", "-F", "--field":
            guard index + 1 < args.count else { return .unknown }
            hasFields = true
            graphQLArguments.add(field: args[index + 1], readsFile: arg == "-F" || arg == "--field")
            index += 2
        case "-H", "--header":
            guard index + 1 < args.count, ghStandardAPIHeader(args[index + 1]) else { return .unknown }
            index += 2
        case "--input":
            return .unknown
        case "-p", "--preview", "-q", "--jq", "-t", "--template":
            guard index + 1 < args.count else { return .unknown }
            index += 2
        case "-i", "--include", "--paginate", "--slurp", "--silent":
            index += 1
        default:
            if let value = arg.value(afterOption: "--method=") {
                guard method == nil else { return .unknown }
                method = value.uppercased()
            } else if let field = arg.value(afterOption: "--field=") {
                hasFields = true
                graphQLArguments.add(field: field, readsFile: true)
            } else if let field = arg.value(afterOption: "--raw-field=") {
                hasFields = true
                graphQLArguments.add(field: field, readsFile: false)
            } else if arg.hasPrefix("--input=") {
                return .unknown
            } else if arg.hasPrefix("--preview=")
                || arg.hasPrefix("--jq=")
                || arg.hasPrefix("--template=") {
                // read-only option with inline value
            } else if arg.hasPrefix("-X"), arg.count > 2 {
                guard method == nil else { return .unknown }
                method = String(arg.dropFirst(2)).uppercased()
            } else if arg.hasPrefix("-f"), arg.count > 2 {
                hasFields = true
                graphQLArguments.add(field: String(arg.dropFirst(2)), readsFile: false)
            } else if arg.hasPrefix("-F"), arg.count > 2 {
                hasFields = true
                graphQLArguments.add(field: String(arg.dropFirst(2)), readsFile: true)
            } else if arg.hasPrefix("-") {
                return .unknown
            } else {
                endpoints.append(arg)
            }
            index += 1
        }
    }
    guard endpoints.count == 1, graphQLArguments.validFields, !graphQLArguments.usesIndirectFieldInput else { return .unknown }
    let verb = method ?? (hasFields ? "POST" : "GET")
    let parts = endpoints[0].split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    guard let pathPart = parts.first else { return .unknown }
    if parts.count == 2 {
        guard verb == "GET", pathPart != "graphql",
              parts[1].wholeMatch(of: /(?:per_page|page)=[0-9]{1,6}(?:&(?:per_page|page)=[0-9]{1,6})*/) != nil
        else { return .unknown }
    }
    let endpoint = String(pathPart)
    if endpoint == "graphql" {
        guard method == nil || method == "POST" else { return .unknown }
        return graphQLArguments.classification
    }
    // Only relative GitHub API paths go through this method classifier.
    guard endpoint.wholeMatch(of: #/\/?[a-zA-Z0-9_{][a-zA-Z0-9_{}./-]*/#) != nil,
          !endpoint.split(separator: "/").contains("..") else { return .unknown }
    let path = endpoint.split(separator: "/").map { part in
        // gh expands these placeholders from repository context.
        ["{owner}", "{repo}", "{branch}"].contains(part) ? "placeholder" : String(part)
    }
    return githubREST.classify([verb == "HEAD" ? "GET" : verb] + path)
}

private func ghStandardAPIHeader(_ header: String) -> Bool {
    header.lowercased().wholeMatch(of: /x-github-api-version:[ ]*[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
        || header.lowercased().wholeMatch(of: /accept:[ ]*application\/vnd\.github\+json/) != nil
}

// Resource and method both matter: some successful POSTs return a new credential.
private let githubREST = CloudCommandPolicy(read: """
    GET user, GET user repos, GET user orgs, GET notifications, GET issues, GET rate_limit
    GET users <id>, GET users <id> repos, GET orgs <id>, GET orgs <id> repos, GET orgs <id> members
    GET repos <id> <id>, GET repos <id> <id> branches, GET repos <id> <id> commits
    GET repos <id> <id> branches <id>, GET repos <id> <id> commits <id>
    GET repos <id> <id> releases latest, GET repos <id> <id> releases tags <id>
    GET repos <id> <id> issues, GET repos <id> <id> issues <number>, GET repos <id> <id> issues <number> comments
    GET repos <id> <id> pulls, GET repos <id> <id> pulls <number>, GET repos <id> <id> pulls <number> files
    GET repos <id> <id> labels, GET repos <id> <id> milestones, GET repos <id> <id> releases
    GET repos <id> <id> actions runs, GET repos <id> <id> actions workflows
    """, write: """
    POST repos <id> <id> issues, PATCH repos <id> <id> issues <number>, POST repos <id> <id> issues <number> comments
    POST repos <id> <id> pulls, PATCH repos <id> <id> pulls <number>, PUT repos <id> <id> pulls <number> merge
    POST repos <id> <id> labels, PATCH repos <id> <id> labels <id>, DELETE repos <id> <id> labels <id>
    POST repos <id> <id> milestones, PATCH repos <id> <id> milestones <number>, DELETE repos <id> <id> milestones <number>
    POST repos <id> <id> releases, PATCH repos <id> <id> releases <number>, DELETE repos <id> <id> releases <number>
    """, disclosure: """
    POST app installations <number> access_tokens, POST repos <id> <id> actions runners registration-token
    POST orgs <id> actions runners registration-token, POST repos <id> <id> actions runners remove-token
    POST orgs <id> actions runners remove-token
    """)

private struct GhGraphQLArguments {
    private var queries: [String] = []
    private var operationNames: [String] = []
    private var hasIndirectFieldInput = false

    private(set) var validFields = true
    var usesIndirectFieldInput: Bool { hasIndirectFieldInput }

    mutating func add(field: String, readsFile: Bool) {
        let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { validFields = false; return }

        let name = String(parts[0])
        let value = String(parts[1])
        if readsFile, value.hasPrefix("@") {
            hasIndirectFieldInput = true
            return
        }
        guard name == "query" || name == "operationName" else { return }
        if name == "query" {
            queries.append(value)
        } else {
            operationNames.append(value)
        }
    }

    var classification: SecretGateRequestClassification {
        guard !hasIndirectFieldInput,
              queries.count == 1,
              operationNames.count <= 1,
              let query = queries.first
        else {
            return .unknown
        }
        return graphQLClassification(query: query, operationName: operationNames.first)
    }
}

private func ghCommandWords(_ args: [String]) -> [String] {
    var index = 0
    while index < args.count {
        let arg = args[index]
        if arg == "--" {
            return []
        }
        if ["-R", "--repo", "--hostname"].contains(arg) {
            index += 2
            continue
        }
        if arg.hasPrefix("--repo=") || arg.hasPrefix("--hostname=") {
            index += 1
            continue
        }
        if arg.hasPrefix("-") {
            return []
        }
        return Array(args[index...])
    }
    return []
}

private extension String {
    func value(afterOption prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}


// Never include an API endpoint, alias expansion, or command operand in history.
func ghDiagnosticCommand(_ arguments: [String]) -> String? {
    let words = ghCommandWords(arguments)
    guard let command = words.first else { return nil }
    if ["api", "status", "browse"].contains(command) { return "gh " + command }
    let path = Array(words.prefix(2))
    guard path.count == 2, ghRequestClassification(path) != .unknown else { return nil }
    return "gh " + path.joined(separator: " ")
}
