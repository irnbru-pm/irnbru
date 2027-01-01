// Builtins follow Automic Vault. Direct API calls also check the operation and response.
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

public func ghRequestClassification(_ args: [String], redactsRedirects: Bool = false) -> SecretGateRequestClassification {
    if ghRequestIsSecretDump(args) { return .secretDump }
    if ghRequestIsReadOnly(args) { return .readOnly }
    if ghRequestIsLocalWrite(args) { return .localWrite }
    let words = ghCommandWords(args)
    guard let command = words.first.map(ghCanonicalCommand) else { return .unknown }
    if command == "api" { return ghApiRequestClassification(Array(words.dropFirst()), redactsRedirects: redactsRedirects) }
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

func ghAPIReviewExplanation(_ arguments: [String]) -> String? {
    let words = ghCommandWords(arguments)
    guard words.first == "api" else { return nil }
    var indirectInput = false
    _ = ghApiRequestClassification(Array(words.dropFirst())) { indirectInput = true }
    return indirectInput
        ? "GitHub CLI reads part of this request from a file or standard input. IrnBru can review a non-sensitive query supplied inline. Keep sensitive values out of the command line."
        : nil
}

private func ghApiRequestClassification(_ args: [String], redactsRedirects: Bool = false, onIndirectInput: () -> Void = {}) -> SecretGateRequestClassification {
    var index = 0
    var endpoints: [String] = []
    var method: String?
    var hasFields = false
    var cachesResponse = false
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
        case "--hostname":
            guard index + 1 < args.count, args[index + 1].lowercased() == "github.com" else { return .unknown }
            index += 2
        case "--cache":
            guard index + 1 < args.count, ghCacheDuration(args[index + 1]) else { return .unknown }
            cachesResponse = true
            index += 2
        case "--input":
            onIndirectInput()
            return .unknown
        case "-p", "--preview", "-q", "--jq", "-t", "--template":
            guard index + 1 < args.count else { return .unknown }
            index += 2
        case "-i", "--include", "--paginate", "--slurp", "--silent", "--allow-escape-sequences":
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
            } else if let host = arg.value(afterOption: "--hostname=") {
                guard host.lowercased() == "github.com" else { return .unknown }
            } else if let duration = arg.value(afterOption: "--cache=") {
                guard ghCacheDuration(duration) else { return .unknown }
                cachesResponse = true
            } else if let header = arg.value(afterOption: "--header=") ?? arg.value(afterOption: "-H") {
                guard ghStandardAPIHeader(header) else { return .unknown }
            } else if arg.hasPrefix("--input=") {
                onIndirectInput()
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
    guard endpoints.count == 1, graphQLArguments.validFields else { return .unknown }
    if graphQLArguments.usesIndirectFieldInput {
        onIndirectInput()
        return .unknown
    }
    let verb = method ?? (hasFields ? "POST" : "GET")
    let endpoint = endpoints[0]
    if endpoint == "graphql" {
        guard method == nil || method == "POST" else { return .unknown }
        return ghAPILevel(graphQLArguments.classification, cachesResponse: cachesResponse)
    }
    guard let path = ghRESTPath(endpoint) else { return .unknown }
    if verb == "GET" || verb == "HEAD" {
        // Older clients and debug traces can print signed log download URLs.
        if path.contains(#//actions/(jobs|runs)/[^/]+(/(steps|attempts)/[^/]+)?/logs$/#),
           !redactsRedirects || cachesResponse { return .unknown }
        if path.contains(#//actions/artifacts/[^/]+/[^/]+$/#)
            || path.contains(#//migrations/[^/]+/archive$/#) { return .unknown }
    }
    if verb != "DELETE", ghReturnsCredential(path) { return .secretDump }

    // As in Automic Vault, new REST routes inherit their HTTP method's gate.
    // Fields imply POST unless the caller explicitly selects a method.
    switch verb {
    case "GET", "HEAD": return ghAPILevel(.readOnly, cachesResponse: cachesResponse)
    case "POST", "PUT", "PATCH", "DELETE": return .mutating
    default: return .unknown
    }
}

private func ghRESTPath(_ endpoint: String) -> String? {
    // Never apply the fallback to a different origin or an ambiguous path.
    guard !endpoint.isEmpty, !endpoint.contains("#"),
          !endpoint.contains(where: { $0.isNewline }) else { return nil }
    let parts = endpoint.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
    if parts.count == 2 {
        for pair in parts[1].split(separator: "&") {
            guard let key = pair.prefix(while: { $0 != "=" }).removingPercentEncoding,
                  !["access_token", "client_secret", "token"].contains(key.lowercased()) else { return nil }
        }
    }
    guard let path = parts[0].removingPercentEncoding?.lowercased(),
          path.wholeMatch(of: #/[a-z0-9_{}@.+~/-]+/#) != nil, !path.contains("//") else { return nil }
    let segments = path.split(separator: "/")
    guard !segments.contains("."), !segments.contains(".."), segments.first != "graphql" else { return nil }
    // gh expands placeholders after authorization. A dynamic route name
    // could otherwise turn an ordinary request into a token request.
    for (index, segment) in segments.enumerated() where segment.contains("{") || segment.contains("}") {
        switch (index, segment) {
        case (1, "{owner}") where segments[0] == "repos" || segments[0] == "orgs",
             (2, "{repo}") where segments[0] == "repos":
            continue
        case (_, "{branch}") where index >= 4 && segments[0] == "repos"
            && ["branches", "commits", "compare", "git"].contains(segments[3]):
            continue
        default: return nil
        }
    }
    return "/" + segments.joined(separator: "/")
}

private func ghReturnsCredential(_ path: String) -> Bool {
    // Match suffixes so repository IDs and alternate prefixes get the same protection.
    if path.hasSuffix("/actions/runners/registration-token")
        || path.hasSuffix("/actions/runners/remove-token")
        || path.hasSuffix("/actions/runners/generate-jitconfig")
        || path.contains("/secret-scanning/alerts")
        || path.contains("/copilot/metrics/reports/") { return true }
    return path.contains(#//app/installations/[^/]+/access_tokens$/#)
        || path.contains(#//app-manifests/[^/]+/conversions$/#)
        || path.contains(#//applications/[^/]+/token(/scoped)?$/#)
}

private func ghAPILevel(_ level: SecretGateRequestClassification, cachesResponse: Bool) -> SecretGateRequestClassification {
    cachesResponse && level == .readOnly ? .localWrite : level
}

private func ghCacheDuration(_ value: String) -> Bool {
    value == "0" || value.wholeMatch(of: /(?:[0-9]+(?:\.[0-9]+)?(?:ns|us|µs|μs|ms|s|m|h))+/) != nil
}

private func ghStandardAPIHeader(_ header: String) -> Bool {
    header.lowercased().wholeMatch(of: /x-github-api-version:[ ]*[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil
        || header.lowercased().wholeMatch(of: /accept:[ ]*application\/vnd\.github(?:\+json|\.diff|\.patch)/) != nil
}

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

package func ghCommandWords(_ args: [String]) -> [String] {
    var customHost = false
    var index = 0
    while index < args.count {
        let arg = args[index]
        if arg == "--" {
            return []
        }
        if ["-R", "--repo", "--hostname"].contains(arg) {
            guard index + 1 < args.count, !args[index + 1].isEmpty, !args[index + 1].hasPrefix("-") else { return [] }
            if arg == "--hostname", args[index + 1].lowercased() != "github.com" { customHost = true }
            index += 2
            continue
        }
        if let host = arg.value(afterOption: "--hostname=") {
            if host.lowercased() != "github.com" { customHost = true }
            index += 1
            continue
        }
        if arg.hasPrefix("--repo=") {
            index += 1
            continue
        }
        if arg.hasPrefix("-") {
            return []
        }
        if customHost && arg == "api" { return [] }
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
