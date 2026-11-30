// Match the complete argv. Each placeholder consumes one operand, never a flag,
// arbitrary command tail, or a second shell word. Unreviewed forms need approval.
import Foundation

struct CloudCommandPolicy: Sendable {
    private let patterns: [([Substring], SecretGateRequestClassification)]

    init(read: String, write: String, disclosure: String) {
        let groups: [(String, SecretGateRequestClassification)] = [
            (disclosure, .secretDump), (write, .mutating), (read, .readOnly)
        ]
        patterns = groups.flatMap { commands, level in
            commands.split { $0 == "," || $0.isNewline }.map { ($0.split(separator: " "), level) }
        }
    }

    func classify(_ args: [String]) -> SecretGateRequestClassification {
        for (pattern, level) in patterns where pattern.count == args.count {
            if zip(pattern, args).allSatisfy(Self.matches) { return level }
        }
        return .unknown
    }

    private static func matches(_ token: Substring, _ arg: String) -> Bool {
        // Some CLIs require --option=value as a single argv element.
        if let split = token.firstIndex(of: "="), token.hasPrefix("--") {
            let prefix = token[...split]
            return arg.hasPrefix(prefix) && matches(token[token.index(after: split)...], String(arg.dropFirst(prefix.count)))
        }
        switch token {
        case "<id>":
            return arg.utf8.count <= 255 && arg.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9._-]*/) != nil
        case "<number>":
            return arg.wholeMatch(of: /[0-9]{1,16}/) != nil
        case "<assignment>":
            return arg.utf8.count <= 4096 && arg.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*=[^\r\n]*/) != nil
        default:
            return token == arg
        }
    }

    static let azure = Self(read: """
        account show, account list, account list-locations, group list, group show --name <id>
        group list --subscription <id>, resource list, resource list --resource-group <id>, vm list, vm list --resource-group <id>
        aks list, keyvault list, storage account list, network vnet list
        """, write: """
        group create --name <id> --location <id>, group delete --name <id>, account set --subscription <id>
        vm start --resource-group <id> --name <id>, vm stop --resource-group <id> --name <id>
        """, disclosure: """
        account get-access-token, account get-access-token --subscription <id>
        keyvault secret show --vault-name <id> --name <id>, storage account keys list --account-name <id>
        aks get-credentials --resource-group <id> --name <id>
        """)

    static let digitalOcean = Self(read: """
        account get, compute droplet list, compute droplet get <id>, compute region list, compute size list
        kubernetes cluster list, kubernetes cluster get <id>, projects list, databases list, compute droplet list --output json
        """, write: """
        compute droplet delete <id>, compute droplet create <id> --region <id> --size <id> --image <id>
        kubernetes cluster create <id>, kubernetes cluster delete <id>, kubernetes cluster upgrade <id>
        """, disclosure: """
        auth token, auth t, kubernetes cluster kubeconfig show <id>, kubernetes cluster kubeconfig save <id>
        databases connection <id>, registry docker-config, registry docker-config <id>, registries docker-config <id>
        """)

    static let vercel = Self(read: """
        whoami, list, ls, project list, project ls, teams list, teams ls, domains list, domains ls
        domains inspect <id>, inspect <id>, tokens list, tokens ls, tokens ls --json, project list --scope <id>
        """, write: """
        deploy, deploy --prod, redeploy <id>, promote <id>, rollback <id>, remove <id>, project add <id>
        project rm <id>, domains add <id>, domains rm <id>, env add <id>, env rm <id>, tokens rm <id>
        """, disclosure: """
        env list, env ls, env ls production, env pull, env pull <id>, pull, pull --environment production, tokens add <id>, tokens create <id>, project token, project token <id>
        """)

    static let firebase = Self(read: """
        login:list, projects:list, apps:list, functions:list, functions:list --project <id>, hosting:sites:list, hosting:sites:get <id>
        hosting:channel:list, firestore:databases:list, firestore:indexes, database:instances:list
        apphosting:backends:list, ext:list
        """, write: """
        deploy, deploy --only hosting, deploy --only functions, projects:create <id>, hosting:sites:create <id>
        hosting:sites:delete <id>, hosting:channel:delete <id>, functions:delete <id>
        functions:secrets:set <id>, functions:secrets:destroy <id>
        """, disclosure: """
        login:ci, functions:secrets:access <id>, apphosting:secrets:access <id>, auth:export <id>
        """)

    static let railway = Self(read: """
        whoami, list, status, status --json, usage, metrics, service list, service ls, service status, service status --json, list --json, logs, logs --json
        deployment list, volume list
        """, write: """
        up, down, redeploy, restart, init, link, unlink, service restart, service redeploy
        variable set <assignment>, variables set <assignment>, variable delete <id>, variables delete <id>
        """, disclosure: """
        variables, variable, vars, var, variables list, variable list, vars list, var list
        variables ls, variable ls, variables --json, variables --kv, variables list --json
        variable list --json, variables list --kv, variable list --kv, variable edit, variables edit, shell, run <id>
        """)

    static let supabase = Self(read: """
        projects list, orgs list, functions list, functions list --project-ref <id>, functions list --remote=<id>
        secrets list, secrets list --project-ref <id>, branches list, migration list, inspect db table-sizes, inspect db index-usage, inspect db db-stats
        """, write: """
        link --project-ref <id>, unlink, db push, db reset, migration up, functions deploy, functions deploy <id>
        functions delete <id>, functions deploy <id> --project-ref <id>, secrets set <assignment>, secrets unset <id>, projects delete <id>
        """, disclosure: """
        projects api-keys, projects api-keys --project-ref <id>, projects api-keys --reveal, projects api-keys --reveal --output json
        projects api-keys --remote=<id>, projects api-keys --remote=<id> --reveal, status, status -o env
        """)

    static let cloudflare = Self(read: """
        zones list, zones get, zones get --zone <id>, accounts list, accounts get
        dns records list, dns records list --zone <id>, dns records get <id>, dns records get <id> --zone <id>, accounts members list
        """, write: """
        zones delete, zones delete --zone <id>, dns records delete <id>, dns records delete <id> --zone <id>
        zones create --name <id> --account-id <id>, zones create --account-id <id> --name <id>
        accounts tokens delete <id>, accounts tokens delete <id> --account <id>
        """, disclosure: "accounts tokens create, accounts tokens roll <id>")

    static let fly = Self(read: """
        status, auth whoami, apps list, orgs list, machine list, machine status <id>, secrets list
        releases, volumes list, regions list
        """, write: """
        deploy, apps create <id>, apps destroy <id>, machine destroy <id>, machine start <id>
        machine stop <id>, scale count <number>, secrets set <assignment>, secrets unset <id>, auth logout
        """, disclosure: "auth token, tokens create org, tokens create deploy, tokens create readonly, tokens create ssh, tokens create wireguard")

    static let google = Self(read: """
        projects list, projects describe <id>, compute instances list, compute zones list, compute regions list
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
        """)
}

extension CloudCommandPolicy {
    // Use literal words from the reviewed policy. An operand can be a password,
    // a query, or a request body, even when the invocation was classified.
    func diagnosticCommand(_ arguments: [String], executable: String) -> String? {
        var longest: ArraySlice<Substring> = []
        for (pattern, _) in patterns {
            let path = pattern.prefix { !$0.hasPrefix("-") && !$0.contains("<") }
            if path.count > longest.count && arguments.starts(with: path, by: { $0 == $1 }) {
                longest = path
            }
        }
        return longest.isEmpty ? nil : executable + " " + longest.joined(separator: " ")
    }
}
