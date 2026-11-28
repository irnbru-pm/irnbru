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
        let target: String
        if words.count == 1 { target = words[0] }
        else if words.count == 4, words[0].hasPrefix("/"), words[1] == "run", words[2] == "--" { target = words[3] }
        else { throw AuthorizationFailure("Use #!/bin/sh or #!/absolute/path/bru run -- /bin/sh. Interpreter arguments are not supported.") }
        guard ["/bin/sh", "/bin/bash", "/bin/zsh"].contains(target) else { throw AuthorizationFailure("This release supports snapshot execution with /bin/sh, /bin/bash, and /bin/zsh.") }
        interpreter = target
        var index = 1
        while index < lines.count && lines[index].trimmingCharacters(in: .whitespaces).isEmpty { index += 1 }
        guard index < lines.count, ["# --- irnbru", "# --- automic-vault"].contains(lines[index]) else { throw AuthorizationFailure("An Irn Script manifest is required immediately after the shebang and optional blank lines.") }
        index += 1
        guard index < lines.count else { throw AuthorizationFailure("Missing capabilities declaration.") }
        var capabilities: [String: SecretGateProtection] = [:]
        var inherit = false
        let legacy = lines[index].hasPrefix("# capabilities:")
        var sections = Set<String>()
        while index < lines.count, lines[index] != "# ---" {
            let start = index
            let header = lines[index]
            let section = String(header.prefix(while: { $0 != ":" }))
            guard sections.insert(section).inserted,
                  !legacy || sections.count == 1,
                  legacy || section != "# capabilities" else { throw AuthorizationFailure("Mixed or duplicate script manifest sections.") }
            if section == "# tools" { throw AuthorizationFailure("Irn Script tool preparation is not supported yet.") }
            if header == "# secrets:" {
                index += 1
                while index < lines.count, lines[index].hasPrefix("#   - ") {
                    let name = String(lines[index].dropFirst(6))
                    let gate = "secret/" + name
                    guard VaultStore.validSecretName(name), capabilities[gate] == nil else {
                        throw AuthorizationFailure("Invalid or duplicate secret name.")
                    }
                    capabilities[gate] = .fullIncludingSecretDumps
                    index += 1
                }
                guard index > start + 1 else { throw AuthorizationFailure("Missing entries in " + header) }
                continue
            }
            switch lines[index] {
            case "# capabilities: {}", "# policies: {}": index += 1
            case "# capabilities: { inherit: true }", "# policies: { inherit: true }": inherit = true; index += 1
            case "# capabilities:", "# policies:":
                index += 1
                while index < lines.count, lines[index].hasPrefix("#   ") {
                    let parts = lines[index].dropFirst(4).components(separatedBy: ": ")
                    guard parts.count == 2, capabilities[parts[0]] == nil else { throw AuthorizationFailure("Invalid or duplicate capability.") }
                    let gate = parts[0]
                    let level: SecretGateProtection
                    switch parts[1] {
                    case "read-only": level = .readOnly
                    case "local-write": level = .readOnlyAndLocalWrites
                    case "write", "trusted": level = .fullExceptSecretDumps
                    case "full": level = .fullIncludingSecretDumps
                    default: throw AuthorizationFailure("Unknown capability level: \(parts[1]).")
                    }
                    let ssh = gate.hasPrefix("ssh-agent/") && UUID(uuidString: String(gate.dropFirst("ssh-agent/".count)))?.uuidString == String(gate.dropFirst("ssh-agent/".count))
                    let secret = legacy && gate.hasPrefix("secret/") && VaultStore.validSecretName(String(gate.dropFirst("secret/".count)))
                    let gitSSH = gate == "git-ssh" && (level == .readOnly || level == .fullExceptSecretDumps)
                    guard gitSSH || (secret && level == .fullIncludingSecretDumps) || gate == "gh" || (["aws", "az", "doctl", "vercel", "firebase", "supabase", "railway", "fly", "cf", "gcloud"].contains(gate) && level != .readOnlyAndLocalWrites) || (gate == "gpg-signing" && level == .readOnlyAndLocalWrites) || (ssh && level == .fullExceptSecretDumps) else { throw AuthorizationFailure("Unsupported gate or capability: \(gate). SSH requires a specific key gate ID.") }
                    capabilities[gate] = level; index += 1
                }
                guard index > start + 1 else { throw AuthorizationFailure("Use an empty mapping for a policy section with no entries.") }
            default: throw AuthorizationFailure("Unsupported Irn Script manifest field.")
            }
        }
        guard !sections.isEmpty, index < lines.count, lines[index] == "# ---",
              !inherit || !sections.contains("# secrets") else { throw AuthorizationFailure("Incomplete or incompatible script manifest.") }
        self.capabilities = capabilities; self.inherit = inherit
    }
    public var executable: String {
        get throws {
            guard interpreter == "/bin/sh" else { return interpreter }
            // macOS sh is a selector that execs a system shell, changing pidversion.
            let selection = "/private/var/select/sh"
            let target: String
            do { target = try FileManager.default.destinationOfSymbolicLink(atPath: selection) }
            catch CocoaError.fileReadNoSuchFile { return "/bin/bash" }
            guard ["/bin/bash", "/bin/dash", "/bin/zsh"].contains(target) else { throw AuthorizationFailure("Unsupported system sh selection.") }
            return target
        }
    }
    public func interpreterArguments(_ arguments: [String]) throws -> [String] {
        (try executable == "/bin/zsh" ? ["-f"] : []) + ["/dev/fd/3"] + arguments
    }
    public func allows(gate: String, classification: SecretGateRequestClassification) -> Bool {
        // SSH policy storage retains its credential-name key; declarations use the public per-key gate ID.
        let declaredGate = gate.hasPrefix("ssh-agent/AV_SSH_CREDENTIAL_") ? "ssh-agent/" + gate.dropFirst("ssh-agent/AV_SSH_CREDENTIAL_".count) : ((gate == "gpg" || gate.hasPrefix("gpg/")) ? "gpg-signing" : gate)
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

    /// A Blessing updates only after review of new bytes. Launcher changes for an
    /// existing revision go through the separate endorsement operation.
    public static func replacement(at path: String, contents: Data, existing: Self?,
                                   adding endorsements: () throws -> [String: LauncherRuntimeRequirement] = { [:] }) throws -> Self? {
        if existing?.contents == contents { return nil }
        let launchers = (existing?.endorsedLaunchers ?? [:]).merging(try endorsements()) { _, new in new }
        return try Self(path: path, contents: contents, endorsedLaunchers: launchers)
    }

    public func endorses(requirement: String, runtime: LauncherRuntimeProtection) -> Bool {
        guard let expected = endorsedLaunchers[requirement] else { return false }
        return expected == runtime.secretGateAdmissionRequirement
    }
    public var digest: String { SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined() }
    public func validateFile() throws {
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
    public func allowsAutomatically(ordinaryDecision: GateDecision) -> Bool {
        guard ordinaryDecision != .deny else { return false }
        switch self {
        case .allow: return true
        case .ordinaryPolicy: return ordinaryDecision == .allow
        case .approvalRequired: return false
        }
    }

    public static func resolve(_ declarations: [ScriptDeclaration], gate: String, classification: SecretGateRequestClassification,
                               gitSSH: GitSSHOperation? = nil, keyPolicyAllows: Bool = false) -> Self {
        let ceilings = declarations.filter { !$0.inherit }
        guard !ceilings.isEmpty else { return .ordinaryPolicy }
        let allowed = ceilings.allSatisfy { declaration in
            let grantsKey = declaration.allows(gate: gate, classification: classification)
            if let gitSSH, let level = declaration.capabilities["git-ssh"] {
                // A Git declaration limits the service. Only an explicit per-key
                // grant can replace approval for an otherwise prompt-only key.
                return level.allows(gitSSH.classification) && (keyPolicyAllows || grantsKey)
            }
            return grantsKey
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
