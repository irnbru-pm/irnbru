import Foundation

// Preserve the av4 allowlist. New upstream commands never gain read authority by prefix.
public enum AWSInvocation {
    public struct ConsoleAction: Equatable, Sendable {
        public let name: String
        public let region: String?
    }
    public static func consoleAction(_ arguments: [String]) throws -> ConsoleAction? {
        guard let name = words(arguments).first, ["login", "logout"].contains(name), !isMetadata(arguments) else { return nil }
        var remaining: [String] = []
        var region: String?
        var args = arguments.makeIterator()
        while let arg = args.next() {
            let option = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            if ["--region", "--profile"].contains(option.first.map(String.init)) {
                let value = option.count == 2 ? String(option[1]) : args.next()
                guard let value, !value.isEmpty, !value.hasPrefix("-") else { throw AWSCredentialError.invalidConfig("missing value for AWS login option") }
                if option[0] == "--region" { region = value }
            } else { remaining.append(arg) }
        }
        guard remaining == [name] else { throw AWSCredentialError.unsupportedRuntime("managed AWS login/logout accepts --profile and --region") }
        return ConsoleAction(name: name, region: region)
    }
    // Only the interactive setup wizard may write the user's AWS config.
    // Never infer this from a prefix or forward arbitrary global options.
    package static func isSSOSetup(_ arguments: [String]) -> Bool {
        var command = [String]()
        var args = arguments.makeIterator()
        var hasProfile = false
        while let arg = args.next() {
            if arg == "--profile" || arg.hasPrefix("--profile=") {
                let value = arg == "--profile" ? args.next() : String(arg.dropFirst(10))
                guard !hasProfile, let value, !value.isEmpty, !value.hasPrefix("-") else { return false }
                hasProfile = true
            } else if !["--no-browser", "--use-device-code"].contains(arg) {
                command.append(arg)
            }
        }
        return command == ["configure", "sso"]
    }

    public static func ssoAction(_ arguments: [String]) throws -> String? {
        let command = words(arguments)
        guard command.count >= 2, command[0] == "sso", ["login", "logout"].contains(command[1]), !command.contains("help") else { return nil }
        // The helper owns these operations. Never silently accept vendor-only options.
        var rest = arguments
        var index = 0
        while index < rest.count {
            if rest[index] == "--profile" {
                guard index + 1 < rest.count else { throw AWSCredentialError.invalidConfig("--profile requires a value") }
                rest.removeSubrange(index...index + 1)
            } else if rest[index].hasPrefix("--profile=") { rest.remove(at: index) }
            else { index += 1 }
        }
        guard rest == ["sso", command[1]] else { throw AWSCredentialError.unsupportedRuntime("managed SSO login/logout accepts only --profile; browser login is handled by IrnBru") }
        return command[1]
    }
    public static func isCredentialRequest(_ arguments: [String]) -> Bool {
        arguments == ["--irnbru-credentials"] || arguments == ["--av5-credentials"]
    }
    public static func credentialFlag(irnbru: Bool) -> String {
        irnbru ? "--irnbru-credentials" : "--av5-credentials"
    }
    private static let values: Set<String> = ["--ca-bundle", "--cli-binary-format", "--cli-input-json", "--cli-input-yaml", "--color", "--endpoint-url", "--max-items", "--output", "--page-size", "--profile", "--query", "--region", "--starting-token"]
    private static let flags: Set<String> = ["--debug", "--no-cli-auto-prompt", "--no-cli-pager", "--no-paginate", "--no-sign-request", "--no-verify-ssl", "--only-show-errors", "--version"]
    public static func words(_ arguments: [String]) -> [String] {
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            if values.contains(arg) { index += 2; continue }
            if flags.contains(arg) || values.contains(where: { arg.hasPrefix($0 + "=") }) { index += 1; continue }
            if arg.hasPrefix("-") { return [] }
            return Array(arguments[index...])
        }
        return []
    }
    public static func longLived(_ arguments: [String], chain: AWSProfileChain) -> Bool {
        let words = words(arguments)
        guard !chain.consoleLogin, chain.sso == nil, chain.selected.roleARN == nil, chain.selected.mfaSerial == nil, words.count >= 2, words[1] != "help" else { return false }
        return classification(arguments, chain: chain) == .secretDump &&
            elevatedOperations[words[0]]?.contains(words[1]) == true &&
            !(words[0] == "sts" && ["assume-role", "get-caller-identity"].contains(words[1]))
    }
    public static func classification(_ arguments: [String], chain: AWSProfileChain) -> SecretGateRequestClassification {
        let command = words(arguments)
        let write = writeRule(command)
        guard optionReviewIssue(arguments, command: command, write: write) == nil else { return .unknown }
        if (try? consoleAction(arguments)) != nil { return .mutating }
        guard command.count >= 2 else { return .unknown }
        let service = command[0], operation = command[1]
        guard service == service.lowercased(), operation == operation.lowercased() else { return .unknown }
        if service == "iam" || service == "sts" && operation != "get-caller-identity" {
            return elevatedOperations[service]?.contains(operation) == true ? .secretDump : .unknown
        }
        if disclosureOperations[service]?.contains(operation) == true { return .secretDump }
        if awsCommandIsReadOnly(service: service, operation: operation) { return .readOnly }
        return write != nil || manualWrites[service]?.contains(operation) == true ? .mutating : .unknown
    }
    // Classify service operations only with reviewed CLI options. Alternate
    // endpoints, file-backed payloads, tracing and new options require review.
    private static let valueOptions: Set<String> = [
        "--profile", "--region", "--output", "--query", "--color", "--page-size", "--max-items",
        "--starting-token", "--max-results", "--filters", "--instance-ids", "--instance-id",
        "--resources", "--tags", "--bucket", "--key", "--prefix", "--delimiter", "--copy-source",
        "--stack-name", "--change-set-name", "--cluster", "--service", "--services", "--task",
        "--function-name", "--table-name", "--queue-name", "--queue-url", "--message-body",
        "--role-arn", "--role-session-name", "--duration-seconds", "--user-name", "--role-name",
        "--policy-arn", "--group-name", "--secret-id", "--name", "--names", "--path",
        "--domain", "--domain-owner", "--repository-names", "--registry-ids", "--key-id",
        "--cluster-name", "--hostname", "--port", "--username", "--expires-in",
        "--image-id", "--instance-type", "--count", "--subnet-id", "--security-group-ids",
        "--desired-count", "--task-definition", "--template-file", "--template-body",
        "--parameters", "--parameter-overrides", "--item", "--update-expression", "--version-id"
    ]
    private static let booleanOptions: Set<String> = [
        "--no-cli-auto-prompt", "--no-cli-pager", "--no-paginate", "--only-show-errors",
        "--recursive", "--dryrun", "--force", "--with-decryption", "--no-with-decryption"
    ]
    static func optionReviewIssue(_ arguments: [String], command: [String]) -> String? {
        optionReviewIssue(arguments, command: command, write: writeRule(command))
    }

    private static func writeRule(_ command: [String]) -> Substring? {
        guard command.count >= 2 else { return nil }
        return awsWriteRules(service: command[0]).split(separator: "\n").first {
            $0.prefix(while: { $0 != " " }) == command[1]
        }
    }

    private static func reviewedOptions(_ command: [String], write: Substring?)
        -> (values: Set<String>, flags: Set<String>, selectors: Set<String>) {
        let selectors: Set<String>
        var allowedValues: Set<String>
        var allowedFlags: Set<String>
        if let write {
            // Modelled writes get only CLI globals and their own input members.
            selectors = []
            allowedValues = ["--profile", "--region", "--output", "--query", "--color"]
            allowedFlags = ["--no-cli-auto-prompt", "--no-cli-pager", "--no-paginate"]
            for option in write.split(separator: " ").dropFirst() {
                if option.first == "+" {
                    allowedFlags.insert("--" + option.dropFirst())
                } else {
                    allowedValues.insert("--" + option)
                }
            }
        } else {
            selectors = awsReadResourceSelectors[command.prefix(2).joined(separator: " ")] ?? []
            allowedValues = valueOptions.union(selectors)
            allowedFlags = booleanOptions
        }
        switch Array(command.prefix(2)) {
        case ["devicefarm", "create-upload"]:
            // The result grants PUT access via a presigned URL.
            allowedValues = ["--profile", "--region", "--output", "--query", "--color",
                             "--project-arn", "--name", "--type", "--content-type"]
            allowedFlags = ["--no-cli-auto-prompt", "--no-cli-pager", "--no-paginate"]
        case ["s3", "cp"], ["s3", "sync"]:
            allowedValues.formUnion(["--content-type", "--cache-control", "--include", "--exclude"])
            allowedFlags.insert("--no-progress")
            if command[1] == "sync" { allowedFlags.formUnion(["--delete", "--size-only", "--exact-timestamps"]) }
        case ["s3", "ls"]:
            allowedFlags.formUnion(["--human-readable", "--summarize"])
        case ["s3api", "list-objects-v2"]:
            allowedValues.formUnion(["--max-keys", "--start-after", "--continuation-token"])
        case ["cloudfront", "create-invalidation"]:
            allowedValues.formUnion(["--distribution-id", "--paths"])
        case ["cloudfront", "list-invalidations"]:
            allowedValues.insert("--distribution-id")
        case ["cloudfront", "get-invalidation"]:
            allowedValues.formUnion(["--distribution-id", "--id"])
        case ["cloudfront", "get-distribution"], ["cloudfront", "get-distribution-config"]:
            allowedValues.insert("--id")
        case ["logs", "describe-log-groups"]:
            allowedValues.insert("--log-group-name-prefix")
        case ["logs", "describe-log-streams"]:
            allowedValues.formUnion(["--log-group-name", "--log-stream-name-prefix"])
        default:
            break
        }
        return (allowedValues, allowedFlags, selectors)
    }

    private static func optionReviewIssue(_ arguments: [String], command: [String], write: Substring?) -> String? {
        let (allowedValues, allowedFlags, selectors) = reviewedOptions(command, write: write)
        let indirectInput = "The invocation reads an argument from a file. IrnBru cannot verify the file contents from the command line."
        var args = arguments.makeIterator()
        while let arg = args.next() {
            if !arg.hasPrefix("-") {
                if arg.hasPrefix("file://") || arg.hasPrefix("fileb://") { return indirectInput }
                continue
            }
            if allowedFlags.contains(arg) { continue }
            let parts = arg.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let option = String(parts[0])
            guard allowedValues.contains(option) else {
                // Use fixed names only. Arbitrary flags and their values may contain secrets.
                switch option {
                case "--endpoint-url": return "--endpoint-url overrides the service endpoint. Omit it to use the configured endpoint."
                case "--debug": return "--debug enables detailed AWS request logging. Retry without it if you do not need that log."
                case "--no-verify-ssl": return "--no-verify-ssl disables TLS certificate verification. Omit it to verify the service certificate."
                case "--cli-input-json", "--cli-input-yaml": return "The request uses a structured input document. IrnBru only classifies this operation with reviewed command-line arguments."
                default: return "An option in this invocation has no reviewed rule for the command."
                }
            }
            let value = parts.count == 2 ? String(parts[1]) : args.next()
            guard let value, !value.isEmpty, !value.hasPrefix("-") else {
                return "Supply a value for " + option + " before retrying."
            }
            if value.hasPrefix("file://") || value.hasPrefix("fileb://") { return indirectInput }
            if selectors.contains(option), !valueOptions.contains(option),
               value.contains("://") || value.contains(where: { $0.isNewline }) {
                return "Supply a literal resource identifier for " + option + "."
            }
        }
        return nil
    }

    // Reviewed service/operation pairs. Unlisted vendor operations require review.
    private static let disclosureOperations: [String: Set<String>] = [
        "configure": ["export-credentials"],
        "devicefarm": ["create-upload"],
        "secretsmanager": ["get-secret-value", "batch-get-secret-value"],
        "ssm": ["get-parameter", "get-parameters", "get-parameters-by-path", "get-parameter-history"],
        "ecr": ["get-login-password", "get-authorization-token"],
        "ecr-public": ["get-login-password", "get-authorization-token"],
        "s3": ["presign"],
        "codeartifact": ["get-authorization-token"],
        "rds": ["generate-db-auth-token"],
        "eks": ["get-token"],
        "kms": ["decrypt", "generate-data-key"],
    ]
    // CLI customizations and previously reviewed writes whose response shapes
    // are too sensitive for automatic inclusion.
    private static let manualWrites: [String: Set<String>] = [
        "s3": ["cp", "mv", "rm", "mb", "rb", "sync"],
        "s3api": ["put-object", "copy-object"],
        "ec2": ["run-instances"],
        "ecs": ["update-service", "create-service", "delete-service", "stop-task"],
        "lambda": ["update-function-code", "publish-version"],
        "cloudformation": ["deploy"],
        "sso": ["login", "logout"],
    ]

    public static func profile(_ arguments: [String], environment: [String: String]) throws -> String {
        var profile = environment["AWS_PROFILE"] ?? environment["AWS_DEFAULT_PROFILE"] ?? "default"
        var index = 0
        while index < arguments.count {
            if arguments[index] == "--profile" {
                index += 1
                guard index < arguments.count else { throw AWSCredentialError.invalidConfig("--profile requires a value") }
                profile = arguments[index]
            } else if arguments[index].hasPrefix("--profile=") { profile = String(arguments[index].dropFirst(10)) }
            index += 1
        }
        guard !profile.isEmpty, profile.utf8.count <= 256, !profile.contains("]"), profile.utf8.allSatisfy({ $0 >= 32 && $0 != 127 }) else { throw AWSCredentialError.invalidConfig("invalid profile name") }
        return profile
    }
    public static func isMetadata(_ args: [String]) -> Bool {
        if args == ["--version"] || args == ["help"] { return true }
        guard (2...3).contains(args.count), args.last == "help" else { return false }
        return args.dropLast().allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") && $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 } }
    }
}

extension AWSInvocation {
    // History outlives the approval prompt. Never copy arbitrary words,
    // positional arguments, inline values or unrecognized flag names into it.
    package static func historySummary(_ arguments: [String]) -> String {
        let command = words(arguments)
        var path = diagnosticCommand(arguments)
        let options = reviewedOptions(command, write: writeRule(command))
        var known = options.values.union(options.flags).union(values).union(flags)
        if command.count >= 2, let row = awsHistoryNames(service: command[0]).split(separator: "\n").first(where: {
            $0.prefix(while: { $0 != " " }) == command[1]
        }) {
            path = "aws " + command[0] + " " + command[1]
            known.formUnion(row.split(separator: " ").dropFirst().map { "--" + $0 })
        }
        var parts = [path ?? "aws <unrecognized command>"]
        for arg in arguments where arg.hasPrefix("-") {
            if parts.count > 48 { parts.append("…"); break }
            let name = String(arg.prefix(while: { $0 != "=" }))
            parts.append(known.contains(name) ? name : "<unrecognized option>")
        }
        return parts.joined(separator: " ")
    }

    package static func diagnosticCommand(_ arguments: [String]) -> String? {
        let words = words(arguments)
        guard let service = words.first else { return nil }
        if ["login", "logout"].contains(service) { return "aws " + service }
        guard words.count >= 2 else { return nil }
        let operation = words[1]
        guard awsCommandIsReadOnly(service: service, operation: operation)
                || writeRule(words) != nil
                || manualWrites[service]?.contains(operation) == true
                || elevatedOperations[service]?.contains(operation) == true
                || disclosureOperations[service]?.contains(operation) == true else { return nil }
        return "aws " + service + " " + operation
    }
}
