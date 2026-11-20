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
        let words = words(arguments).map { $0.lowercased() }
        guard !chain.consoleLogin, chain.sso == nil, chain.selected.roleARN == nil, chain.selected.mfaSerial == nil, words.count >= 2, words[1] != "help" else { return false }
        return words[0] == "iam" || (words[0] == "sts" && !["assume-role", "get-caller-identity"].contains(words[1]))
    }
    public static func classification(_ arguments: [String], chain: AWSProfileChain) -> SecretGateRequestClassification {
        if words(arguments).prefix(2).elementsEqual(["configure", "export-credentials"]) { return .secretDump }
        let command = words(arguments).map { $0.lowercased() }
        if command.count >= 2, command[1] != "help", command[0] == "iam" || (command[0] == "sts" && !["assume-role", "get-caller-identity"].contains(command[1])) { return .secretDump }
        let words = words(arguments)
        guard words.count >= 2 else { return .unknown }
        return awsCommandIsReadOnly(service: words[0], operation: words[1]) ? .readOnly : .mutating
    }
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
