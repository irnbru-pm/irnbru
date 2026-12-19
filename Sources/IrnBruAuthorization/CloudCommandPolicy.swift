// Match the complete argv. Each placeholder consumes one operand, never a flag,
// arbitrary command tail, or a second shell word. Unreviewed forms need approval.
import Foundation

struct CloudCommandPolicy: Sendable {
    private let patterns: [([Substring], SecretGateRequestClassification)]

    // Some formatters expose extra fields. Review modifiers for the commands that use them.
    struct Modifiers: Sendable {
        let commands: [[Substring]]
        let options: [[Substring]]

        init(_ commands: String, _ options: String) {
            self.commands = commands.split(separator: ",").map { $0.split(separator: " ") }
            self.options = options.split(separator: ",").map { $0.split(separator: " ") }
        }

        func prefixLength(in args: ArraySlice<String>) -> Int? {
            guard let first = args.first else { return nil }
            for option in options {
                if args.count >= option.count, zip(option, args).allSatisfy(CloudCommandPolicy.matches) {
                    return option.count
                }
                if option.count == 2, first.hasPrefix("--"), let equal = first.firstIndex(of: "="),
                   CloudCommandPolicy.matches(option[0], String(first[..<equal])),
                   CloudCommandPolicy.matches(option[1], String(first[first.index(after: equal)...])) {
                    return 1
                }
            }
            return nil
        }
    }

    private let modifiers: [Modifiers]
    private let disclosureFamilies: Set<String>

    init(read: String, write: String, disclosure: String, modifiers: [Modifiers] = [], disclosureFamilies: Set<String> = []) {
        self.disclosureFamilies = disclosureFamilies
        self.modifiers = modifiers
        let groups: [(String, SecretGateRequestClassification)] = [
            (disclosure, .secretDump), (write, .mutating), (read, .readOnly)
        ]
        patterns = groups.flatMap { commands, level in
            commands.split { $0 == "," || $0.isNewline }.map { ($0.split(separator: " "), level) }
        }
    }

    func classify(_ args: [String]) -> SecretGateRequestClassification {
        if let command = args.first, disclosureFamilies.contains(command) { return .secretDump }
        let applicable = modifiers.filter { group in
            group.commands.contains { args.starts(with: $0, by: { $0 == $1 }) }
        }
        for (pattern, level) in patterns {
            var expected = pattern[...]
            var input = args[...]
            while let argument = input.first {
                if let token = expected.first {
                    // A required option and its operand must match together. A modifier
                    // between them must never turn a missing operand into a valid one.
                    let takesValue = token.hasPrefix("-") && !token.contains("=")
                        && expected.dropFirst().first.map { !$0.hasPrefix("-") } == true
                    let unit = expected.prefix(takesValue ? 2 : 1)
                    if input.starts(with: unit, by: { Self.matches($1, $0) }) {
                        input = input.dropFirst(unit.count)
                        expected = expected.dropFirst(unit.count)
                        continue
                    }
                }
                // Keep the literal subcommand path intact before consuming its modifiers.
                guard expected.first.map({ $0.hasPrefix("-") || $0.hasPrefix("<") }) ?? true,
                      argument.hasPrefix("-"),
                      let count = applicable.lazy.compactMap({ $0.prefixLength(in: input) }).first else { break }
                input = input.dropFirst(count)
            }
            if expected.isEmpty && input.isEmpty { return level }
        }
        return .unknown
    }

    private static func matches(_ token: Substring, _ arg: String) -> Bool {
        // Some CLIs require --option=value as a single argv element.
        if let split = token.firstIndex(of: "="), token.hasPrefix("--") {
            let prefix = token[...split]
            return arg.hasPrefix(prefix) && matches(token[token.index(after: split)...], String(arg.dropFirst(prefix.count)))
        }
        if token.contains("|") { return token.split(separator: "|").contains(Substring(arg)) }
        switch token {
        case "<id-name-columns>":
            let columns = arg.split(separator: ",", omittingEmptySubsequences: false)
            return columns.allSatisfy { $0 == "ID" || $0 == "Name" } && !arg.isEmpty
        case "<zone>":
            return arg.wholeMatch(of: /[a-fA-F0-9]{32}/) != nil
        case "<profile>":
            return arg.wholeMatch(of: /[a-zA-Z0-9_-]{1,64}/) != nil && !arg.hasPrefix("-")
        case "<app>":
            return arg.wholeMatch(of: /[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?/) != nil
        case "<id>":
            return arg.utf8.count <= 255 && arg.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9._-]*/) != nil
        case "<release-tag>":
            return arg.utf8.count <= 255 && arg.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9._-]*(?:@[a-zA-Z0-9_][a-zA-Z0-9._-]*)?/) != nil
        case "<number>":
            return arg.wholeMatch(of: /[0-9]{1,16}/) != nil
        case "<assignment>":
            return arg.utf8.count <= 4096 && arg.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*=[^\r\n]*/) != nil
        default:
            return token == arg
        }
    }

    static let azure = Self(read: """
        account show, account list, account list-locations, group list, group show --name|-n <id>, group exists --name|-n|--resource-group|-g <id>
        group list --subscription <id>, resource list, resource list --resource-group <id>, vm list, vm list --resource-group <id>
        aks list, keyvault list, storage account list, network vnet list
        """, write: """
        group create --name|-n <id> --location|-l <id>, group delete --name|-n <id>, account set --subscription <id>
        vm start --resource-group <id> --name <id>, vm stop --resource-group <id> --name <id>
        """, disclosure: """
        account get-access-token, account get-access-token --subscription <id>
        keyvault secret show --vault-name <id> --name <id>, storage account keys list --account-name <id>
        aks get-credentials --resource-group <id> --name <id>
        """, modifiers: [
        Modifiers("account show, account list, group list, group show, group exists, resource list, vm list, account get-access-token", "--output|-o json|jsonc|yaml|yamlc|table|tsv|none, --only-show-errors, --subscription <id>"),
        Modifiers("account show, account list, group show, group list, resource list, vm list", "--query id|name|location|[].id|[].name|[].location"),
    ])

    static let digitalOcean = Self(read: """
        account get, compute droplet list, compute droplet ls, compute droplet get <id>, compute region list, compute size list
        compute domain list, compute domain ls, compute domain records list <id>, compute domain records ls <id>
        kubernetes cluster list, kubernetes cluster get <id>, projects get <id>, projects list, databases list, compute droplet list --output json
        """, write: """
        compute droplet delete <id>, compute droplet create <id> --region <id> --size <id> --image <id>
        kubernetes cluster create <id>, kubernetes cluster delete <id>, kubernetes cluster upgrade <id>
        """, disclosure: """
        auth token, auth t, auth init, kubernetes cluster kubeconfig show <id>, kubernetes cluster kubeconfig save <id>
        databases connection <id>, registry docker-config, registry docker-config <id>, registries docker-config <id>
        """, modifiers: [
        Modifiers("account get, projects list, compute droplet list, compute droplet ls, compute domain, compute region list, compute size list, auth token, registry docker-config", "--output|-o json|text, --context <id>"),
        Modifiers("account get, projects list, compute droplet list, compute droplet ls", "--no-header"),
        Modifiers("projects list, compute droplet list, compute droplet ls", "--format <id-name-columns>"),
        Modifiers("account get", "--format Email|UUID|Status"),
        Modifiers("databases connection, kubernetes cluster kubeconfig show", "--show, --context <id>"),
    ])

    static let vercel = Self(read: """
        whoami, list, ls, list <id>, ls <id>, project list, project ls, teams list, teams ls, domains list, domains ls
        domains inspect <id>, inspect <id>, tokens list, tokens ls, tokens ls --json, project list --scope <id>
        """, write: """
        deploy, deploy --prod, redeploy <id>, promote <id>, rollback <id>, remove <id>, project add <id>
        project rm <id>, domains add <id>, domains rm <id>, env add <id>, env rm <id>, tokens rm <id>
        """, disclosure: """
        env list, env ls, env ls production, env pull, env pull <id>, pull, pull --environment production, tokens add <id>, tokens create <id>, project token, project token <id>
        """, modifiers: [
        Modifiers("list, ls, inspect, project, teams, domains, deploy, env, tokens, pull", "--scope|-S <id>"),
    ])

    static let firebase = Self(read: """
        login:list, projects:list, apps:list, functions:list, functions:list --project <id>, hosting:sites:list, hosting:sites:get <id>, apps:list IOS|ANDROID|WEB
        hosting:channel:list, firestore:databases:list, firestore:indexes, database:instances:list
        apphosting:backends:list, ext:list
        """, write: """
        deploy, deploy --only hosting, deploy --only functions, projects:create <id>, hosting:sites:create <id>
        hosting:sites:delete <id>, hosting:channel:delete <id>, functions:delete <id>
        functions:secrets:set <id>, functions:secrets:destroy <id>
        """, disclosure: """
        login:ci, functions:secrets:access <id>, apphosting:secrets:access <id>, auth:export <id>
        """, modifiers: [
        Modifiers("projects:list, apps:list, hosting:sites:list, deploy, functions:secrets:access", "--project|-P <id>, --json|-j, --non-interactive"),
        Modifiers("hosting:channel:list", "--site <id>, --project|-P <id>, --json|-j"),
        Modifiers("deploy", "--only hosting|functions"),
    ])

    static let railway = Self(read: """
        whoami, list, status, status --json, usage, metrics, list --json, logs, logs --json
        deployment list
        """, write: """
        up, down, deploy, redeploy, restart, init, link, unlink, login, logout, delete
        service list, service ls, service status, service status --json, service restart, service redeploy, service link <id>, service delete|rm|remove <id>
        domain, domain <id>, volume list, volume ls, environment link <id>, environment new|create|add <id>, environment delete|rm|remove <id>
        var|vars|variable|variables set <assignment>, var|vars|variable|variables delete|rm|remove <id>
        """, disclosure: """
        variables, variable, vars, var, variables list, variable list, vars list, var list
        variables --json, variables --kv, variables list --json
        variable list --json, variables list --kv, variable list --kv, var|vars|variable|variables edit, var|vars|variable|variables ls
        """, modifiers: [
        Modifiers("whoami, list, status, service list, service status, deployment list, variables, variable, vars, var", "--json"),
        Modifiers("deployment list", "--limit <number>"),
        Modifiers("deploy", "--template|-t <id>, --variable|-v <assignment>"),
        Modifiers("deployment list, service status", "--project|-p <id>, --service|-s <id>, --environment|-e <id>"),
    ], disclosureFamilies: ["run", "shell", "local"])

    static let hog = Self(
        read: "auth status, whoami",
        write: "auth logout, auth logout --all",
        disclosure: "",
        modifiers: [Modifiers("auth status, whoami", "-o json, --output json")])

    static let supabase = Self(read: """
        projects list, orgs list, functions list, functions list --project-ref <id>, functions list --remote=<id>
        secrets list, secrets list --project-ref <id>, branches list, migration list, inspect db table-sizes, inspect db index-usage, inspect db db-stats
        inspect db index-stats, inspect db table-stats, inspect db index-sizes, inspect db bloat
        inspect db vacuum-stats, inspect db toast-sizes, inspect db table-record-counts, inspect db cache-hit
        """, write: """
        link --project-ref <id>, unlink, db push, db reset, migration up, functions deploy, functions deploy <id>
        functions delete <id>, functions deploy <id> --project-ref <id>, secrets set <assignment>, secrets unset <id>, projects delete <id>
        """, disclosure: """
        projects api-keys, projects api-keys --project-ref <id>, projects api-keys --reveal, projects api-keys --reveal --output json
        projects api-keys --remote=<id>, projects api-keys --remote=<id> --reveal, status, status -o env
        """, modifiers: [
        Modifiers("projects list, orgs list, functions list, branches list, projects api-keys", "--output-format json|text|stream-json, --output|-o pretty|json|yaml|table|csv"),
        Modifiers("functions list, branches list, projects api-keys", "--project-ref <id>"),
        Modifiers("projects api-keys", "--reveal"),
        Modifiers("inspect db", "--remote, --remote=<id>, --output-format json|text|stream-json"),
    ])

    static let cloudflare = Self(read: """
        zones list, zones get, zones get --zone <id>, accounts list, accounts get
        dns records list, dns records list --zone <id>, dns records get <id>, dns records get <id> --zone <id>, accounts members list
        """, write: """
        zones delete, zones delete --zone <id>, dns records delete <id>, dns records delete <id> --zone <id>
        zones create --name <id> --account-id <id>, zones create --account-id <id> --name <id>
        accounts tokens delete <id>, accounts tokens delete <id> --account <id>
        """, disclosure: "accounts tokens create, accounts tokens roll <id>", modifiers: [
        Modifiers("zones, accounts, dns records", "--profile <profile>, --quiet"),
        Modifiers("zones list, dns records list, accounts members list", "--page <number>, --per-page <number>"),
        Modifiers("zones list, dns records list", "--name <id>"),
        Modifiers("dns records list", "--zone|-z <zone>, --type A|AAAA|CNAME|MX|NS|TXT|SRV|CAA"),
    ])

    static let fly = Self(read: """
        status, auth whoami, apps list, orgs list, machine list, machines list, machine ls, machines ls, machine status <id>, machines status <id>, secrets list
        releases, volumes list, regions list
        """, write: """
        deploy, apps create <id>, apps destroy <id>, machine destroy <id>, machine start <id>
        machine stop <id>, machine run <id>, scale count <number>, scale memory <number>, scale vm <id>, scale show, secrets set <assignment>, secrets unset <id>, secrets import, auth logout
        """, disclosure: "auth token, tokens create org, tokens create deploy, tokens create readonly, tokens create ssh, tokens create wireguard", modifiers: [
        Modifiers("secrets import", "--stage, --detach"),
        Modifiers("status, apps list, machine list, machines list, machine ls, machines ls, volumes list, releases", "--json|-j, --app|-a <app>"),
    ])

    static let google = Self(read: """
        projects list, projects describe <id>, compute instances list, compute zones list, compute regions list
        compute networks list, compute networks subnets list, iam service-accounts list
        storage buckets list, run services list, functions list, container clusters list, services list
        projects list --limit=<number>, compute instances list --project=<id>, run services list --region=<id>
        secrets list, secrets versions list <id>
        """, write: """
        auth revoke, projects create <id>, projects delete <id>, services enable <id>, services disable <id>
        compute instances start <id> --zone <id>, compute instances stop <id> --zone <id>
        secrets delete <id>
        """, disclosure: """
        secrets versions access latest --secret <id>, secrets versions access <number> --secret <id>
        container clusters get-credentials <id> --region <id>, container clusters get-credentials <id> --zone <id>
        """, modifiers: [
        Modifiers("projects list, compute instances list, compute zones list, compute regions list, compute networks list, compute networks subnets list, iam service-accounts list, run services list, services list", "--limit <number>, --page-size <number>, --project <id>"),
        Modifiers("projects list, compute zones list, compute regions list, services list", "--format json|yaml|table|text"),
        Modifiers("projects list", "--format value(projectId)|value(name)"),
        Modifiers("run services list", "--region <id>"),
    ])
}

extension CloudCommandPolicy {
    // Use literal words from the reviewed policy. An operand can be a password,
    // a query, or a request body, even when the invocation was classified.
    func diagnosticCommand(_ arguments: [String], executable: String) -> String? {
        if let command = arguments.first, disclosureFamilies.contains(command) { return executable + " " + command }
        var longest: ArraySlice<String> = []
        for (pattern, _) in patterns {
            let path = pattern.prefix { !$0.hasPrefix("-") && !$0.contains("<") }
            if path.count > longest.count && arguments.starts(with: path, by: { Self.matches($1, $0) }) {
                longest = arguments.prefix(path.count)
            }
        }
        return longest.isEmpty ? nil : executable + " " + longest.joined(separator: " ")
    }
}
