import Foundation
import Darwin
import CryptoKit

public let blessedScriptMaximumBytes = 1024 * 1024

private enum BlessedScriptFileError: Error, LocalizedError {
    case cannotOpen
    case cannotVerifyPath
    case cannotReadMetadata
    case notRegularFile
    case tooLarge
    case pathChanged
    case cannotRead

    var errorDescription: String? {
        switch self {
        case .cannotOpen: "script could not be opened securely"
        case .cannotVerifyPath: "script path could not be verified"
        case .cannotReadMetadata: "script metadata could not be read"
        case .notRegularFile: "script is not a regular file"
        case .tooLarge: "script exceeds the 1 MiB size limit"
        case .pathChanged: "script path changed while it was being verified"
        case .cannotRead: "script contents could not be read"
        }
    }
}

public func readBlessedScript(path: String) throws -> Data {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard descriptor >= 0 else { throw BlessedScriptFileError.cannotOpen }
    defer { close(descriptor) }

    var info = stat()
    var resolvedPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    var canonicalPath = [CChar](repeating: 0, count: Int(MAXPATHLEN))
    guard fcntl(descriptor, F_GETPATH, &resolvedPath) == 0,
          path.withCString({ realpath($0, &canonicalPath) }) != nil
    else {
        throw BlessedScriptFileError.cannotVerifyPath
    }
    let openedPath = String(
        decoding: resolvedPath.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
        as: UTF8.self
    )
    let canonicalPathString = String(
        decoding: canonicalPath.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) },
        as: UTF8.self
    )
    guard fstat(descriptor, &info) == 0 else { throw BlessedScriptFileError.cannotReadMetadata }
    guard info.st_mode & S_IFMT == S_IFREG else { throw BlessedScriptFileError.notRegularFile }
    guard info.st_size >= 0, info.st_size <= blessedScriptMaximumBytes else { throw BlessedScriptFileError.tooLarge }
    guard openedPath == canonicalPathString else { throw BlessedScriptFileError.pathChanged }

    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while data.count <= blessedScriptMaximumBytes {
        let limit = min(buffer.count, blessedScriptMaximumBytes + 1 - data.count)
        let count = buffer.withUnsafeMutableBytes {
            Darwin.read(descriptor, $0.baseAddress, limit)
        }
        if count == 0 { return data }
        if count < 0 {
            if errno == EINTR { continue }
            throw BlessedScriptFileError.cannotRead
        }
        data.append(contentsOf: buffer.prefix(count))
    }
    throw BlessedScriptFileError.tooLarge
}

public struct ScriptDeclaration: Codable, Equatable, Sendable {
    public let interpreter: String
    public let capabilities: [String: SecretGateProtection]
    public let inherit: Bool
    public init(contents: Data) throws {
        guard contents.count <= blessedScriptMaximumBytes, let text = String(data: contents, encoding: .utf8), !text.contains("\0") else { throw AuthorizationFailure("Script must be UTF-8 and at most 1 MiB.") }
        let lines = text.components(separatedBy: "\n")
        guard let first = lines.first, first.hasPrefix("#!") else { throw AuthorizationFailure("An absolute interpreter shebang is required.") }
        let words = first.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let command = words.count >= 3 && words[0].hasPrefix("/") && words[1...2].elementsEqual(["run", "--"])
            ? words.dropFirst(3) : words[...]
        guard let target = command.first, target.hasPrefix("/"),
              !target.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              command.count == 1 || (URL(fileURLWithPath: target).lastPathComponent == "uv" && command.dropFirst().elementsEqual(["run", "--script"]))
        else { throw AuthorizationFailure("Declare an absolute interpreter path. For uv, use an absolute uv path with run --script.") }
        interpreter = target
        var index = 1
        while index < lines.count && lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
        guard index < lines.count, lines[index] == "# --- irnbru" else { throw AuthorizationFailure("A Blessed Script manifest is required immediately after the shebang and optional blank lines.") }
        index += 1
        guard index < lines.count else { throw AuthorizationFailure("Missing policies or secrets declaration.") }
        var capabilities: [String: SecretGateProtection] = [:]
        var inherit = false
        var sections = Set<String>()
        while index < lines.count, lines[index] != "# ---" {
            let start = index
            let header = lines[index]
            let section = String(header.prefix(while: { $0 != ":" }))
            guard sections.insert(section).inserted else { throw AuthorizationFailure("Duplicate script manifest section.") }
            if section == "# tools" { throw AuthorizationFailure("Blessed Script tool preparation is not supported yet.") }
            if header == "# secrets:" {
                index += 1
                while index < lines.count, lines[index].hasPrefix("#   - ") {
                    let name = String(lines[index].dropFirst(6))
                    let keyring = KeyringEntry.validGrant(name)
                    let gate = keyring ? name : "secret/" + name
                    guard keyring || VaultStore.validSecretName(name), capabilities[gate] == nil else {
                        throw AuthorizationFailure("Invalid or duplicate secret name.")
                    }
                    capabilities[gate] = .fullIncludingSecretDumps
                    index += 1
                }
                guard index > start + 1 else { throw AuthorizationFailure("Missing entries in " + header) }
                continue
            }
            switch lines[index] {
            case "# capabilities:", "# capabilities: {}", "# capabilities: { inherit: true }":
                throw AuthorizationFailure("Use policies for tools and secrets for named entries.")
            case "# policies: {}": index += 1
            case "# policies: { inherit: true }": inherit = true; index += 1
            case "# policies:":
                index += 1
                while index < lines.count, lines[index].hasPrefix("#   ") {
                    let parts = lines[index].dropFirst(4).components(separatedBy: ": ")
                    guard parts.count == 2, capabilities[parts[0]] == nil else { throw AuthorizationFailure("Invalid or duplicate policy.") }
                    capabilities[parts[0]] = try Self.permission(for: parts[0], action: parts[1])
                    index += 1
                }
                guard index > start + 1 else { throw AuthorizationFailure("Use an empty mapping for a policy section with no entries.") }
            default: throw AuthorizationFailure("Unsupported Blessed Script manifest field.")
            }
        }
        guard !sections.isEmpty, index < lines.count, lines[index] == "# ---",
              !inherit || !sections.contains("# secrets") else { throw AuthorizationFailure("Incomplete or incompatible script manifest.") }
        self.capabilities = capabilities; self.inherit = inherit
    }

    private static func permission(for gate: String, action: String) throws -> SecretGateProtection {
        let choices: [(String, SecretGateProtection)]
        switch gate {
        case "gpg":
            choices = [("sign", .readOnlyAndLocalWrites)]
        case "git-ssh":
            choices = [("fetch", .readOnly), ("push", .fullExceptSecretDumps)]
        case let key where key == "ssh-agent" || key.hasPrefix("ssh-agent/"):
            if gate != "ssh-agent" {
                let id = String(gate.dropFirst("ssh-agent/".count))
                guard UUID(uuidString: id)?.uuidString == id else {
                    throw AuthorizationFailure("Use ssh-agent/<UUID> for one SSH key.")
                }
            }
            choices = [("authenticate", .fullExceptSecretDumps)]
        case "gh", "aws", "az", "doctl", "vercel", "firebase", "hog", "supabase", "railway", "fly", "cf", "gcloud":
            var levels: [(String, SecretGateProtection)] = [("read-only", .readOnly)]
            if gate == "gh" { levels.append(("local-write", .readOnlyAndLocalWrites)) }
            choices = levels + [("write", .fullExceptSecretDumps), ("full", .fullIncludingSecretDumps)]
        case "gpg-signing":
            throw AuthorizationFailure("Use gpg: sign to sign with the selected key.")
        default:
            throw AuthorizationFailure("Unknown Blessed Script policy ‘\(gate)’.")
        }
        guard let permission = choices.first(where: { $0.0 == action }) else {
            let examples = choices.map { "\(gate): \($0.0)" }.joined(separator: " or ")
            throw AuthorizationFailure("Invalid policy ‘\(gate): \(action)’. Use \(examples).")
        }
        return permission.1
    }

    public struct ReviewedPermission: Identifiable, Sendable {
        public let id: String
        public let tool: String
        public let access: String
    }

    public var reviewedPermissions: [ReviewedPermission] {
        capabilities.sorted { $0.key < $1.key }.map { gate, level in
            func row(_ tool: String, _ access: String) -> ReviewedPermission {
                ReviewedPermission(id: gate, tool: tool, access: access)
            }
            switch gate {
            case "gpg": return row("GPG", "Sign with the selected key")
            case "git-ssh":
                return row("Git over SSH", level == .readOnly ? "Fetch from any repository"
                    : "Fetch and push to any repository, including force pushes and ref deletion")
            case "ssh-agent": return row("SSH Agent", "Authenticate with any enrolled key at any destination")
            case let key where key.hasPrefix("ssh-agent/"):
                return row("SSH Agent", "Authenticate with key \(key.dropFirst("ssh-agent/".count)) at any destination")
            case let name where name.hasPrefix("secret/") || name.hasPrefix("keyring/"):
                return row(name, "Read this secret")
            default:
                let access = switch level {
                case .readOnly: "Read only"
                case .readOnlyAndLocalWrites: "Read and write locally"
                case .fullExceptSecretDumps: "Read and write"
                case .fullIncludingSecretDumps: "Full access, including secret disclosure"
                default: level.title
                }
                return row(gate == "gh" ? "GitHub" : gate, access)
            }
        }
    }

    public var usesShellSnapshot: Bool {
        ["/bin/sh", "/bin/bash", "/bin/zsh", "/opt/bru/bin/sh", "/opt/bru/bin/bash", "/opt/bru/bin/zsh"].contains(interpreter)
    }

    public var interpreterWarning: String? {
        guard !usesShellSnapshot else { return nil }
        return "This interpreter opens the script by path. The file can change between review and execution. Python, uv, and other runtimes can load packages or plugins that change even after the script starts. That code can use the script’s approved permissions."
    }

    public var executable: String {
        get throws {
            guard interpreter == "/bin/sh" else {
                let url = URL(fileURLWithPath: interpreter).resolvingSymlinksInPath()
                if usesShellSnapshot && interpreter.hasPrefix("/opt/bru/") {
                    let parts = url.pathComponents
                    guard parts.count == 8, parts[1...3].elementsEqual(["opt", "bru", "pkg"]),
                          ["bash", "zsh", "dash"].contains(parts[4]), parts[6] == "bin", parts[7] == parts[4],
                          (interpreter.hasSuffix("/sh") || interpreter.hasSuffix("/" + parts[7])),
                          ProtectedLauncher.accepts(url) else { throw AuthorizationFailure("Cannot verify the IrnBru shell installation.") }
                }
                return url.path
            }
            // macOS sh is a selector that execs a system shell, changing pidversion.
            let selection = "/private/var/select/sh"
            let target: String
            do { target = try FileManager.default.destinationOfSymbolicLink(atPath: selection) }
            catch CocoaError.fileReadNoSuchFile { return "/bin/bash" }
            guard ["/bin/bash", "/bin/dash", "/bin/zsh"].contains(target) else { throw AuthorizationFailure("Unsupported system sh selection.") }
            return target
        }
    }
    public func interpreterArguments(_ arguments: [String], scriptPath: String) throws -> [String] {
        if usesShellSnapshot {
            return (URL(fileURLWithPath: try executable).lastPathComponent == "zsh" ? ["-f"] : []) + ["/dev/fd/3"] + arguments
        }
        let prefix = URL(fileURLWithPath: interpreter).lastPathComponent == "uv" ? ["run", "--script"] : []
        return prefix + [scriptPath] + arguments
    }
    public func allows(gate: String, classification: SecretGateRequestClassification) -> Bool {
        if isSSHAgentGateID(gate), let level = capabilities["ssh-agent"] {
            return level.allows(classification)
        }
        // SSH policy storage retains its credential-name key; declarations use the public per-key gate ID.
        let declaredGate = gate.hasPrefix("ssh-agent/AV_SSH_CREDENTIAL_") ? "ssh-agent/" + gate.dropFirst("ssh-agent/AV_SSH_CREDENTIAL_".count) : (gate.hasPrefix("gpg/") ? "gpg" : gate)
        return capabilities[declaredGate]?.allows(classification) == true
    }
}

public struct ScriptBlessing: Codable, Equatable, Sendable {
    public let revision: UUID
    public let path: String
    public let contents: Data
    public let declaration: ScriptDeclaration
    private var usesSignedLauncherKeys: Bool? = true
    public private(set) var endorsedLaunchers: [String: LauncherRuntimeRequirement]
    public init(path: String, contents: Data, endorsedLaunchers: [String: LauncherRuntimeRequirement] = [:]) throws {
        self.revision = UUID(); self.path = path; self.contents = contents
        declaration = try ScriptDeclaration(contents: contents); self.endorsedLaunchers = endorsedLaunchers
    }
    public mutating func upgradeLauncherKeys(in settings: LauncherSettings) {
        guard usesSignedLauncherKeys != true else { return }
        endorsedLaunchers = settings.upgradedKeys(endorsedLaunchers)
        usesSignedLauncherKeys = true
    }

    public func endorsing(_ launcher: String, runtime: LauncherRuntimeRequirement) throws -> Self {
        var launchers = endorsedLaunchers
        launchers[launcher] = runtime
        return try Self(path: path, contents: contents, endorsedLaunchers: launchers)
    }

    public func removingEndorsement(_ launcher: String) throws -> Self {
        var launchers = endorsedLaunchers
        guard launchers.removeValue(forKey: launcher) != nil else { throw AuthorizationFailure("Launcher endorsement is unavailable.") }
        return try Self(path: path, contents: contents, endorsedLaunchers: launchers)
    }

    /// A Blessing updates only after review of new bytes. Launcher changes for an
    /// existing revision go through the separate endorsement operation.
    public static func replacement(at path: String, contents: Data, existing: Self?,
                                   adding endorsements: () throws -> [String: LauncherRuntimeRequirement] = { [:] }) throws -> Self? {
        if let existing, existing.contents == contents, existing.hasValidDeclaration { return nil }
        let retained = existing.flatMap { $0.hasValidDeclaration ? $0.endorsedLaunchers : nil }
        let launchers = (retained ?? [:]).merging(try endorsements()) { _, new in new }
        return try Self(path: path, contents: contents, endorsedLaunchers: launchers)
    }

    // A standing endorsement covers the reviewed script across argument changes.
    // Only admitted launchers count, never the identity shown for a trust offer.
    package func requiresRunApproval(_ evidence: ExecutionEvidence) -> Bool {
        guard declaration.inherit || !declaration.capabilities.isEmpty else { return false }
        guard evidence.kind == .blessedScriptRun, evidence.launcherVerificationFailure == nil,
              !evidence.exceedsIntermediaryLimit else { return true }
        return !evidence.launchers.contains { launcher in
            (evidence.intermediary == nil || evidence.admitsLauncher(launcher))
                && endorses(requirement: launcher.requirement, runtime: launcher.runtime)
        }
    }

    public func endorses(requirement: String, runtime: LauncherRuntimeProtection) -> Bool {
        guard let expected = endorsedLaunchers[requirement] else { return false }
        return expected == runtime.secretGateAdmissionRequirement
    }
    public var digest: String { SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined() }
    public var hasValidDeclaration: Bool {
        (try? ScriptDeclaration(contents: contents)) == declaration
    }

    public func validateFile() throws {
        guard hasValidDeclaration else { throw AuthorizationFailure("Invalid script permissions. Update the manifest and run bru bless again.") }
        guard try readBlessedScript(path: path) == contents else { throw AuthorizationFailure("Script changed. Run bru bless again to review it.") }
    }
}

public struct ScriptWireRequest: Codable, Sendable {
    public let operation: String
    public let path: String
    public let arguments: [String]
    public let endorse: Bool
    public let child: Int32?
    public init(_ operation: String, path: String = "", arguments: [String] = [], endorse: Bool = false, child: Int32? = nil) {
        self.operation = operation; self.path = path; self.arguments = arguments; self.endorse = endorse; self.child = child
    }
}

public enum ScriptCapabilityDecision: Equatable, Sendable {
    case ordinaryPolicy, allow, approvalRequired
    public func allowsAutomatically(ordinaryDecision: GateDecision, exceedsIntermediaryLimit: Bool = false) -> Bool {
        guard ordinaryDecision != .deny else { return false }
        switch self {
        case .allow: return true
        // Interpreter depth limits inherited launcher authority, not an explicit script grant.
        case .ordinaryPolicy: return !exceedsIntermediaryLimit && ordinaryDecision == .allow
        case .approvalRequired: return false
        }
    }

    public static func resolve(_ declarations: [ScriptDeclaration], gate: String, classification: SecretGateRequestClassification,
                               gitSSH: GitSSHOperation? = nil) -> Self {
        let ceilings = declarations.filter { !$0.inherit }
        guard !ceilings.isEmpty else { return .ordinaryPolicy }
        let allowed = ceilings.allSatisfy { declaration in
            if isSSHAgentGateID(gate), let gitSSH, let level = declaration.capabilities["git-ssh"] {
                return level.allows(gitSSH.classification)
            }
            return declaration.allows(gate: gate, classification: classification)
        }
        return allowed ? .allow : .approvalRequired
    }
}

public struct ScriptBlessingSummary: Codable, Sendable {
    public enum FileStatus: String, Codable, Sendable {
        case reviewed, changed, unavailable
    }
    public let path: String
    public let revision: UUID
    public let digest: String
    public let declaration: ScriptDeclaration
    public let endorsedLaunchers: [String: LauncherRuntimeRequirement]
    public let fileStatus: FileStatus?
    public init(_ blessing: ScriptBlessing, fileStatus: FileStatus? = nil) {
        path = blessing.path; revision = blessing.revision; digest = blessing.digest
        declaration = blessing.declaration; endorsedLaunchers = blessing.endorsedLaunchers
        self.fileStatus = fileStatus
    }
}
