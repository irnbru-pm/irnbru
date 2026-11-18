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
    if command == "api" {
        return ghApiRequestClassification(Array(words.dropFirst())) == .readOnly
    }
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
    if command == "api" { return .mutating }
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

private enum GhApiRequestClassification {
    case readOnly
    case indirectGraphQLInput
    case other
}

private func ghApiRequestClassification(_ args: [String]) -> GhApiRequestClassification {
    var index = 0
    var endpoints: [String] = []
    var method: String?
    var hasFields = false
    var graphQLArguments = GhGraphQLArguments()
    while index < args.count {
        let arg = args[index]
        switch arg {
        case "--":
            return .other
        case "-X", "--method":
            guard index + 1 < args.count else { return .other }
            method = args[index + 1].uppercased()
            index += 2
        case "-f", "--raw-field", "-F", "--field":
            guard index + 1 < args.count else { return .other }
            hasFields = true
            graphQLArguments.add(field: args[index + 1], readsFile: arg == "-F" || arg == "--field")
            index += 2
        case "--input":
            return .other
        case "-H", "--header", "-p", "--preview", "--cache", "-q", "--jq", "-t", "--template", "--hostname":
            guard index + 1 < args.count else { return .other }
            index += 2
        case "-i", "--include", "--paginate", "--slurp", "--silent", "--verbose":
            index += 1
        default:
            if let value = arg.value(afterOption: "--method=") {
                method = value.uppercased()
            } else if let field = arg.value(afterOption: "--field=") {
                hasFields = true
                graphQLArguments.add(field: field, readsFile: true)
            } else if let field = arg.value(afterOption: "--raw-field=") {
                hasFields = true
                graphQLArguments.add(field: field, readsFile: false)
            } else if arg.hasPrefix("--input=") {
                return .other
            } else if arg.hasPrefix("--header=")
                || arg.hasPrefix("--preview=")
                || arg.hasPrefix("--cache=")
                || arg.hasPrefix("--jq=")
                || arg.hasPrefix("--template=")
                || arg.hasPrefix("--hostname=") {
                // read-only option with inline value
            } else if arg.hasPrefix("-X"), arg.count > 2 {
                method = String(arg.dropFirst(2)).uppercased()
            } else if arg.hasPrefix("-f"), arg.count > 2 {
                hasFields = true
                graphQLArguments.add(field: String(arg.dropFirst(2)), readsFile: false)
            } else if arg.hasPrefix("-F"), arg.count > 2 {
                hasFields = true
                graphQLArguments.add(field: String(arg.dropFirst(2)), readsFile: true)
            } else if arg.hasPrefix("-") {
                return .other
            } else {
                endpoints.append(arg)
            }
            index += 1
        }
    }
    guard endpoints.count == 1 else { return .other }
    if endpoints[0] == "graphql" {
        if graphQLArguments.usesIndirectFieldInput { return .indirectGraphQLInput }
        return graphQLArguments.isReadOnly ? .readOnly : .other
    }
    return (method ?? (hasFields ? "POST" : "GET")) == "GET" ? .readOnly : .other
}

private struct GhGraphQLArguments {
    private var queries: [String] = []
    private var operationNames: [String] = []
    private var hasIndirectFieldInput = false

    var usesIndirectFieldInput: Bool { hasIndirectFieldInput }

    mutating func add(field: String, readsFile: Bool) {
        let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return }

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

    var isReadOnly: Bool {
        guard !hasIndirectFieldInput,
              queries.count == 1,
              operationNames.count <= 1,
              let query = queries.first
        else {
            return false
        }
        return graphQLRequestIsReadOnly(query: query, operationName: operationNames.first)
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

