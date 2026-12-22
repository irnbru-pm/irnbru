import Foundation
import Security
import CProcessInfo

public struct ProcessExecution: Hashable, Sendable {
    public let pid: Int32
    public let version: Int32
    public let started: UInt64
    public let uid: UInt32
    public let session: UInt32
    public let path: String

    init(_ raw: AVProcessIdentity) {
        var raw = raw
        pid = raw.pid; version = raw.pidversion; started = raw.start_usec
        uid = raw.euid; session = raw.audit_session_id
        path = withUnsafePointer(to: &raw.path) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4096) { String(cString: $0) }
        }
    }
    public static func capture(_ pid: Int32) throws -> Self {
        var raw = AVProcessIdentity()
        guard av_process_identity(pid, &raw), raw.pidversion > 0 else {
            throw AuthorizationFailure("Process execution identity is unavailable.")
        }
        return Self(raw)
    }
    // Presentation only. Resolve the process itself, without launcher inheritance.
    package func focusIdentity() -> String? {
        var text: CFString?
        guard let anchor = try? requirement(launcherAnchor),
              let live = liveProcessSigningInformation(pid: pid, requirement: anchor), live.matchesRequirement,
              let value = live.information[kSecCodeInfoDesignatedRequirement],
              SecRequirementCopyString(value as! SecRequirement, [], &text) == errSecSuccess, let text,
              let identity = SignedLauncherIdentity(designated: text as String, information: live.information,
                                                    isBundle: live.bundleURL != nil),
              (try? Self.capture(pid)) == self else { return nil }
        return identity.key
    }

    public func validate() throws {
        guard try Self.capture(pid) == self else { throw AuthorizationFailure("Process execution changed.") }
    }
}

public struct VerifiedLauncher: Equatable, Sendable {
    public let execution: ProcessExecution
    public let identifier: String
    public let requirement: String
    public let runtime: LauncherRuntimeProtection
    private let fallbackName: String
    // Display the verified app bundle’s name, not its possibly differently named executable.
    public var name: String {
        bundlePath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? fallbackName
    }
    // Old gate rows recorded only the vendor requirement. Preserve restrictions
    // when enrollment metadata cannot identify which bundled executable was meant.
    public internal(set) var legacyRequirement: String? = nil
    public internal(set) var endorsedHelperRequirement: String? = nil
    public internal(set) var bundlePath: String? = nil
    // Preserve gate restrictions saved for this individual executable before tool enrollment.
    var individualToolKey: String? = nil

    init(execution: ProcessExecution, identifier: String, requirement: String, runtime: LauncherRuntimeProtection,
         name: String, legacyRequirement: String? = nil, endorsedHelperRequirement: String? = nil,
         bundlePath: String? = nil, individualToolKey: String? = nil) {
        self.execution = execution; self.identifier = identifier; self.requirement = requirement; self.runtime = runtime
        fallbackName = name
        self.legacyRequirement = legacyRequirement; self.endorsedHelperRequirement = endorsedHelperRequirement
        self.bundlePath = bundlePath; self.individualToolKey = individualToolKey
    }
}

public enum ManagedTarget: String, Sendable {
    case keyring, github, az, doctl, fly, cf, gcloud, aws, awsLauncher, sshClient, gpg, scriptRunner, blessedScriptRun, managementApp, vercel, firebase, hog, supabase, railway
    var requirement: String {
        switch self {
        case .scriptRunner, .blessedScriptRun: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.bru\""
        case .managementApp: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru\""
        case .gpg: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gpg\""
        case .sshClient: "anchor apple or anchor apple generic"
        case .fly: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.fly\""
        case .az: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.az\""
        case .keyring, .doctl, .vercel, .firebase, .hog, .supabase, .railway: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.\(rawValue)\""
        case .cf: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.cf\""
        case .gcloud: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gcloud\""
        case .github: ghRequirement
        case .aws: "anchor apple generic and certificate leaf[subject.OU] = \"94KV3E626L\""
        case .awsLauncher: "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.aws-launcher\""
        }
    }
}

public struct ExecutionEvidence: Equatable, Sendable {
    public let kind: ManagedTarget
    public let target: ProcessExecution
    public let targetCodeHash: Data
    public let ancestors: [ProcessExecution]
    public private(set) var launchers: [VerifiedLauncher]
    public let arguments: [String]
    public let workingDirectory: String

    public internal(set) var settings = LauncherSettings()

    public static func capture(pid: Int32, requiredTarget: String, kind: ManagedTarget = .github) throws -> Self {
        try capture(process: ProcessExecution.capture(pid), requiredTarget: requiredTarget, kind: kind, authenticated: false)
    }

    private(set) var claudeGitShell: ProcessExecution?
    private(set) var authenticatedPeer = false
    public internal(set) var launcherVerificationFailure: String?
    package enum InheritanceBlock: Equatable, Sendable {
        case unapproved(String)
        case multipleIntermediaries(outer: String, inner: String)

        package var reason: String {
            switch self {
            case .unapproved(let reason): return reason
            case let .multipleIntermediaries(outer, inner):
                return "This command passed through \(outer) → \(inner). IrnBru allows only one intermediary, even if both are approved. Allow Once applies to this command only."
            }
        }
    }
    package internal(set) var inheritanceBlock: InheritanceBlock?
    package var launcherInheritanceBlocked: String? { inheritanceBlock?.reason }
    package var exceedsIntermediaryLimit: Bool {
        if case .multipleIntermediaries = inheritanceBlock { return true }
        return false
    }
    package internal(set) var intermediary: LauncherIntermediary?
    package internal(set) var launcherBehindIntermediary: VerifiedLauncher?

    package var intermediaryOffer: LauncherIntermediary? {
        guard launchers.isEmpty, !exceedsIntermediaryLimit, launcherVerificationFailure == nil,
              let intermediary, launcherBehindIntermediary == intermediary.launcher else { return nil }
        return intermediary
    }

    // Cache key only. The next request must independently capture this exact
    // route, including the settings revision written by this approval.
    package func expectedAfterTrust(_ saved: LauncherSettings) -> Self? {
        guard let intermediary, launcherBehindIntermediary == intermediary.launcher,
              launchers.isEmpty, case .unapproved = inheritanceBlock,
              !intermediary.isAllowed(in: settings), intermediary.isAllowed(in: saved) else { return nil }
        var expected = self
        expected.settings = saved
        expected.launchers = [intermediary.launcher] + intermediary.additionalIdentities
        expected.inheritanceBlock = nil
        expected.launcherBehindIntermediary = nil
        return expected
    }

    // Every request revalidates the full ancestry. Only verified Git steps
    // may be rebound to a new execution within the same signing route.
    var verifiedGitParents: Set<ProcessExecution> = []

    private static func capture(process target: ProcessExecution, requiredTarget: String, kind: ManagedTarget, authenticated: Bool, seals: RequestSeals? = nil) throws -> Self {
        try target.validate()
        let pid = target.pid
        let hash: Data
        if kind == .sshClient {
            // Socket clients never authorize themselves. Without a verified launcher,
            // a valid authentication request requires one-time review.
            guard target.uid == getuid(), target.path == requiredTarget else { throw AuthorizationFailure("Invalid SSH peer.") }
            hash = Data()
        } else {
            guard target.uid == getuid(), target.path == requiredTarget,
                  let signing = processSigningInformation(pid: pid, requirement: authenticated ? nil : try requirement(kind.requirement), mode: authenticated ? .authenticatedPeer : .full),
                  authenticated || signing.matchesRequirement,
                  launcherRuntimeProtection(signingInformation: signing.information) == .hardened,
                  (kind == .aws || (signing.information[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]).isEmpty),
                  let targetHash = signing.information[kSecCodeInfoUnique] as? Data else {
                throw AuthorizationFailure("The Target does not match its required identity and runtime protections.")
            }
            hash = targetHash
        }
        let settings = try LauncherSettings.load()
        var failure: String?
        var inheritanceBlocked: InheritanceBlock?
        func record(_ reason: String) { if failure == nil { failure = reason } }
        let arguments = try processArguments(pid)
        var claudeShell: ProcessExecution?
        var intermediary: LauncherIntermediary?
        var gitParents = Set<ProcessExecution>()
        let (ancestors, launchers, application) = try ancestry(of: target, kind: kind, settings: settings,
            arguments: arguments, seals: seals, onClaudeGitShell: { claudeShell = $0 },
            onVerifiedGit: { gitParents.insert($0) }, onIntermediary: { intermediary = $0 }, onFailure: record) {
            inheritanceBlocked = $0
        }
        let cwd = try workingDirectory(of: pid)
        var result = Self(kind: kind, target: target, targetCodeHash: hash, ancestors: ancestors,
                          launchers: launchers, arguments: arguments,
                          workingDirectory: cwd)
        result.claudeGitShell = claudeShell
        result.verifiedGitParents = gitParents
        result.launcherVerificationFailure = failure
        result.inheritanceBlock = inheritanceBlocked
        result.launcherBehindIntermediary = application
        result.authenticatedPeer = authenticated
        result.intermediary = intermediary
        result.settings = settings
        try target.validate()
        return result
    }

    private static func parentApplication(in ancestors: ArraySlice<ProcessExecution>, settings: LauncherSettings, seals: RequestSeals?) throws -> VerifiedLauncher? {
        for execution in ancestors.reversed() where execution.path.contains(".app/Contents/MacOS/") {
            if let candidate = try verifiedLaunchers(execution, settings: settings, seals: seals).first(where: {
                guard let bundle = $0.bundlePath else { return false }
                return execution.path == bundle + "/Contents/MacOS/" + URL(fileURLWithPath: execution.path).lastPathComponent
            }) {
                return candidate
            }
        }
        return nil
    }

    static func ancestry(of target: ProcessExecution, kind: ManagedTarget = .github, settings: LauncherSettings,
                         arguments: [String] = [], seals: RequestSeals? = nil, onClaudeGitShell: (ProcessExecution) -> Void = { _ in },
                         onVerifiedGit: (ProcessExecution) -> Void = { _ in },
                         onIntermediary: (LauncherIntermediary) -> Void = { _ in },
                         onFailure: (String) -> Void = { _ in },
                         onBlock: (InheritanceBlock) -> Void = { _ in }) throws -> ([ProcessExecution], [VerifiedLauncher], VerifiedLauncher?) {
        var launchers: [VerifiedLauncher] = []
        var blocked: ProcessExecution?
        func block(_ reason: String, at execution: ProcessExecution) {
            blocked = execution
            onBlock(.unapproved(reason))
        }
        var inGitSSHChain = kind == .sshClient
        let ancestors = try originalAncestors(of: target)
        var remaining = ancestors[...]
        // Only this exact transport can cross a shell without enabling general shell inheritance.
        if kind == .sshClient,
           let claude = try? ClaudeGitSSH.launchers(ancestors: ancestors, ssh: target, arguments: arguments, settings: settings, seals: seals) {
            launchers = claude
            onClaudeGitShell(ancestors[0])
            onVerifiedGit(ancestors[1])
            remaining = ancestors.dropFirst(3) // Bash, Git and Claude were verified together.
            inGitSSHChain = false
        }
        for execution in remaining {
            // The managed AWS launcher stays alive while its matching vendor CLI runs.
            if kind == .aws, execution == ancestors.first, try execution.isManagedAWSRelay(for: target) { continue }
            // Git can start another Git process before launching SSH (for example, pull starts fetch).
            if inGitSSHChain || (launchers.isEmpty && kind == .gpg) {
                if try execution.isGitSSHParent() {
                    onVerifiedGit(execution)
                    continue
                }
                if URL(fileURLWithPath: execution.path).lastPathComponent == "git" {
                    block("This Git process could not be verified.", at: execution)
                    break
                }
            }
            inGitSSHChain = false
            let executable = URL(fileURLWithPath: execution.path).lastPathComponent
            if try execution.isTrustedLauncherRelay() { continue }
            let candidates = try verifiedLaunchers(execution, settings: settings, seals: seals, onFailure: onFailure)
            if let interpreter = execution.interpreter(candidates) {
                // Count live interpreters before considering their own enrollment.
                // Verified transports below them were consumed above.
                let enrolled = candidates.filter {
                    $0.endorsedHelperRequirement == nil && settings.launchers[$0.requirement] != nil
                }
                if launchers.isEmpty, let index = ancestors.firstIndex(of: execution),
                   let parent = ancestors.dropFirst(index + 1).first {
                    let identities = try verifiedLaunchers(parent, settings: settings, seals: seals, onFailure: onFailure)
                    if parent.interpreter(identities) != nil {
                        onBlock(.multipleIntermediaries(outer: URL(fileURLWithPath: parent.path).lastPathComponent,
                                                       inner: executable))
                        // Keep the nearest enrolled identity for denial checks only.
                        let display = try enrolled.first ?? parentApplication(in: ancestors[(index + 2)...], settings: settings, seals: seals)
                        return (ancestors, [], display)
                    }
                    if enrolled.isEmpty, kind != .managementApp, kind != .scriptRunner,
                       let owner = identities.first, owner.runtime.secretGateAdmissionRequirement != nil,
                       !owner.requirement.hasPrefix("bru-tool:"),
                       let verified = try execution.intermediaryIdentity(seals: seals) {
                        let route = LauncherIntermediary(path: execution.path, identity: verified.identity, launcher: owner, appleSigned: verified.appleSigned,
                                                         additionalIdentities: Array(identities.dropFirst()))
                        onIntermediary(route)
                        if route.isAllowed(in: settings) {
                            launchers = identities
                            break
                        }
                        block("\(execution.path) needs permission to use \(owner.name)’s launcher rules.", at: execution)
                        return (ancestors, [], owner)
                    }
                }
                if !enrolled.isEmpty {
                    launchers += enrolled
                    break
                }
                block(interpreter == .shell ? "A shell cannot pass through launcher permissions." : "Python cannot pass through launcher permissions.", at: execution)
                break
            } else if !candidates.isEmpty {
                launchers += candidates
            } else {
                let name = String(reflecting: String(executable.prefix(60)))
                block("\(name) isn’t approved to pass through launcher permissions.", at: execution)
                break
            }
        }
        let application: VerifiedLauncher?
        if launchers.isEmpty, let blocked, let index = ancestors.firstIndex(of: blocked) {
            application = try parentApplication(in: ancestors[(index + 1)...], settings: settings, seals: seals)
        } else { application = nil }
        if kind == .managementApp {
            launchers = try verifiedLaunchers(target, settings: settings, seals: seals, onFailure: onFailure) + launchers
        }
        return (ancestors, launchers, application)
    }

    private static func workingDirectory(of pid: Int32) throws -> String {
        var cwd = [CChar](repeating: 0, count: 4096)
        guard av_process_cwd(pid, &cwd, cwd.count) else { throw AuthorizationFailure("Working directory is unavailable.") }
        return String(decoding: cwd.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    package static func originalAncestors(of target: ProcessExecution) throws -> [ProcessExecution] {
        var child = AVProcessIdentity()
        guard av_process_identity(target.pid, &child) else { throw AuthorizationFailure("Target exited.") }
        var ancestors: [ProcessExecution] = []
        var seen: Set<Int32> = [target.pid]
        for _ in 0..<32 {
            var parent = AVProcessIdentity()
            if !av_original_parent_identity(&child, &parent) {
                // Apple's login relay changes effective UID but preserves original ancestry.
                var rechecked = AVProcessIdentity()
                guard av_original_login_parent_identity(&child, &parent),
                      let login = liveProcessSigningInformation(pid: child.ppid, requirement: try requirement("anchor apple and identifier com.apple.login")),
                      login.matchesRequirement, av_original_login_parent_identity(&child, &rechecked),
                      ProcessExecution(parent) == ProcessExecution(rechecked) else { break }
            }
            guard seen.insert(parent.pid).inserted else { throw AuthorizationFailure("Cyclic process ancestry.") }
            let execution = ProcessExecution(parent)
            guard execution.uid == target.uid, execution.session == target.session else { break }
            ancestors.append(execution)
            child = parent
        }
        return ancestors
    }

    // A fresh full verification for a single authorization boundary. Recheck the
    // mutable inputs synchronously when the helper resumes on its policy actor.
    package struct Verification: Sendable {
        package let evidence: ExecutionEvidence
        package let seals: RequestSeals
        fileprivate let signingStates: [SigningState?]

        fileprivate struct SigningState: Equatable, Sendable {
            let flags: UInt32
            let offset: Int64
            let hash: Data

            init?(_ execution: ProcessExecution) {
                var state = AVProcessSigningEvidence()
                guard av_process_signing_evidence(execution.pid, &state) else { return nil }
                flags = state.flags
                offset = state.offset
                hash = withUnsafeBytes(of: state.cdhash) { Data($0) }
            }
        }

        @MainActor package func revalidate() async throws {
            let current = try await evidence.verify(seals: seals)
            try current.validateCurrent(evidence)
        }

        package func validateCurrent(_ request: ExecutionEvidence) throws {
            guard evidence == request, try LauncherSettings.load() == evidence.settings,
                  signingStates == ([request.target] + request.ancestors).map(SigningState.init) else {
                throw AuthorizationFailure("The reviewed request or launcher settings changed.")
            }
            try evidence.validateProcess()
        }
    }

    // Call only after the listener requirement and message audit token matched this execution.
    package static func captureVerified(peer target: ProcessExecution, kind: ManagedTarget = .github, seals: RequestSeals = RequestSeals()) throws -> Verification {
        try captureVerified(target, requiredTarget: target.path, kind: kind, authenticated: true, seals: seals)
    }

    @concurrent package static func inspect(_ target: ProcessExecution, requiredTarget: String, kind: ManagedTarget, seals: RequestSeals = RequestSeals()) async throws -> Verification {
        try captureVerified(target, requiredTarget: requiredTarget, kind: kind, authenticated: false, seals: seals)
    }

    private static func captureVerified(_ target: ProcessExecution, requiredTarget: String, kind: ManagedTarget, authenticated: Bool, seals: RequestSeals) throws -> Verification {
        let ancestors = try originalAncestors(of: target)
        let states = ([target] + ancestors).map(Verification.SigningState.init)
        let evidence = try capture(process: target, requiredTarget: requiredTarget, kind: kind, authenticated: authenticated, seals: seals)
        guard evidence.target == target, evidence.ancestors == ancestors else {
            throw AuthorizationFailure("The execution or launch chain changed during verification.")
        }
        return Verification(evidence: evidence, seals: seals, signingStates: states)
    }

    package func validateProcess() throws {
        guard try Self.originalAncestors(of: target) == ancestors,
              try processArguments(target.pid) == arguments,
              try Self.workingDirectory(of: target.pid) == workingDirectory else {
            throw AuthorizationFailure("The reviewed execution or launch chain changed.")
        }
        if let shell = claudeGitShell, try !ClaudeGitSSH.matches(shell: processCommandLine(shell.pid), ssh: arguments) {
            throw AuthorizationFailure("The reviewed Git shell command changed.")
        }
        try target.validate()
    }

    @concurrent package func verify(seals: RequestSeals) async throws -> Verification {
        let states = ([target] + ancestors).map(Verification.SigningState.init)
        try validate(seals: seals)
        return Verification(evidence: self, seals: seals, signingStates: states)
    }

    public func validate() throws { try validate(seals: nil) }

    package func validate(seals: RequestSeals?) throws {
        let current = try Self.capture(process: target, requiredTarget: target.path, kind: kind, authenticated: authenticatedPeer, seals: seals)
        guard current == self else { throw AuthorizationFailure("The reviewed execution or launch chain changed.") }
    }
}

extension ProcessExecution {
    func matchesAppleTool(_ identifier: String) throws -> Bool {
        let expected = try requirement("anchor apple and identifier \"" + identifier + "\"")
        guard liveProcessSigningInformation(pid: pid, requirement: expected)?.matchesRequirement == true else { return false }
        try validate()
        return true
    }

    fileprivate enum Interpreter { case shell, python }

    fileprivate func interpreter(_ candidates: [VerifiedLauncher]) -> Interpreter? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        if ["sh", "bash", "zsh", "dash"].contains(name) { return .shell }
        if name.lowercased().wholeMatch(of: /python([0-9]+(\.[0-9]+)?)?/) != nil ||
            candidates.contains(where: { ToolLauncher.signer(identifier: $0.identifier)?.tool == .python }) {
            return .python
        }
        return nil
    }

    // Interpreters never become independent launchers through this check.
    // Use their own signing identity, never a parent endorsement or a tool alias.
    func intermediaryIdentity(seals: RequestSeals? = nil) throws -> (identity: IntermediaryIdentity, appleSigned: Bool)? {
        let url = URL(fileURLWithPath: path)
        if av_process_signing_status(pid) == AV_PROCESS_SIGNING_UNTRUSTED {
            guard ProtectedLauncher.accepts(url), isLauncherHelperExecutable(at: url) else { return nil }
            try validate()
            return (.protectedPath(path), false)
        }
        guard let live = processSigningInformation(pid: pid, requirement: try requirement(launcherAnchor), mode: .launcher),
              live.matchesRequirement,
              let code = signedLauncherCode(self, live: live, seals: seals, onFailure: { _ in }),
              let runtime = code.runtime.secretGateAdmissionRequirement else { return nil }
        // Only Apple’s own signature can preselect trust. Developer ID also satisfies the broader launcher anchor.
        let appleSigned = processSigningInformation(pid: pid, requirement: try requirement("anchor apple"),
                                                    mode: .launcher)?.matchesRequirement == true
        try validate()
        return (.signed(requirement: code.identity.key, identifier: code.signer.identifier, runtime: runtime), appleSigned)
    }

    fileprivate func isTrustedLauncherRelay() throws -> Bool {
        if path == "/opt/bru/bin/bru" {
            return ProtectedLauncher.accepts(URL(fileURLWithPath: path))
        }
        if path == "/usr/bin/login" { return try matchesAppleTool("com.apple.login") }
        return false
    }

    fileprivate func isManagedAWSRelay(for target: ProcessExecution) throws -> Bool {
        guard Self.isManagedAWSLauncherPath(path, for: target.path) else { return false }
        let expected = try requirement(ManagedTarget.awsLauncher.requirement)
        guard let signing = liveProcessSigningInformation(pid: pid, requirement: expected),
              signing.matchesRequirement,
              launcherRuntimeProtection(signingInformation: signing.information) == .hardened,
              (signing.information[kSecCodeInfoEntitlementsDict] as? [String: Any] ?? [:]).isEmpty
        else { return false }
        try validate()
        return true
    }

    static func isManagedAWSLauncherPath(_ launcher: String, for target: String) -> Bool {
        guard let match = launcher.wholeMatch(of: #/\/opt\/bru\/pkg\/awscli\/([a-zA-Z0-9_+@-][a-zA-Z0-9._+@-]{0,254})\/bin\/aws/#),
              !match.1.contains("..") else { return false }
        return target == "/opt/bru/pkg/awscli/\(match.1)/vendor/aws"
    }
}

private let ghRequirement = "anchor apple generic and certificate leaf[subject.OU] = \"ZU76A67LGU\" and identifier \"dev.mxcl.irnbru.gh\""
func requirement(_ text: String) throws -> SecRequirement {
    var result: SecRequirement?
    guard SecRequirementCreateWithString(text as CFString, [], &result) == errSecSuccess, let result else {
        throw AuthorizationFailure("Invalid code requirement.")
    }
    return result
}

let launcherAnchor = "anchor apple or (anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists)"
let excludedLauncherIdentifiers: Set<String> = [
    "dev.mxcl.irnbru.aws-launcher", "dev.mxcl.irnbru.cli", "dev.mxcl.irnbru.bru",
    "com.apple.zsh", "com.apple.bash", "com.apple.sh", "com.apple.login",
]

private func signedLauncherCode(_ execution: ProcessExecution, live: LiveProcessSigningInformation,
                                seals: RequestSeals?, onFailure: (String) -> Void)
    -> (identity: SignedLauncherIdentity, signer: HelperSigner, hash: Data, runtime: LauncherRuntimeProtection)? {
    let info = live.information
    let runtime = launcherRuntimeProtection(signingInformation: info)
    guard let liveHash = info[kSecCodeInfoUnique] as? Data,
          let identifier = info[kSecCodeInfoIdentifier] as? String,
          let value = info[kSecCodeInfoDesignatedRequirement] else { return nil }
    let designated = value as! SecRequirement
    var text: CFString?
    guard SecRequirementCopyString(designated, [], &text) == errSecSuccess, let text else { return nil }
    let url = URL(fileURLWithPath: execution.path)
    guard let identity = SignedLauncherIdentity(designated: text as String, information: info, isBundle: live.bundleURL != nil),
          identity.executable == nil || identity.executable == url.lastPathComponent else { return nil }
    let signer = HelperSigner(identifier: identifier, team: info[kSecCodeInfoTeamIdentifier] as? String, executableName: identity.executable)
    if let bundle = live.bundleURL, bundle.pathExtension == "app",
       let failure = LauncherScan.mainSealFailure(bundle: bundle, executable: url, liveHash: liveHash, execution: execution, seals: seals) {
        onFailure(failure)
        return nil
    }
    return (identity, signer, liveHash, runtime)
}

func verifiedLaunchers(_ execution: ProcessExecution, settings: LauncherSettings, seals: RequestSeals? = nil, onFailure: (String) -> Void = { _ in }) throws -> [VerifiedLauncher] {
    // An interpreter or arbitrary nested helper does not gain the containing app's identity.
    var name = [CChar](repeating: 0, count: 1024)
    let id = av_process_signing_identifier(execution.pid, &name, name.count) ? String(cString: name) : nil
    if let id, excludedLauncherIdentifiers.contains(id) { return [] }
    let liveSigning = processSigningInformation(pid: execution.pid, requirement: try requirement(launcherAnchor), mode: .launcher)
    guard let live = liveSigning, live.matchesRequirement else {
        let selectedSigner = id.map { identifier in
            settings.launchers.values.contains { prefs in
                prefs.parentSigner?.identifier == identifier ||
                    prefs.selectedHelpers?.values.contains(where: { $0.signer?.identifier == identifier }) == true
            }
        } ?? false
        if selectedSigner || (liveSigning == nil && av_process_signing_status(execution.pid) == AV_PROCESS_SIGNING_CANDIDATE) {
            onFailure("macOS could not match the running launcher to its enrolled signing identity.")
            return []
        }
        let path = execution.path
        let url = URL(fileURLWithPath: path)
        let pathKey = ProtectedLauncher.key(for: path)
        let tool = ToolLauncher.bottle(at: url)
        let key = tool.flatMap { settings.launchers[$0.key]?.protectedToolPath == path ? $0.key : nil } ?? pathKey
        guard path.hasPrefix("/opt/bru/"), let selected = settings.launchers[key],
              (key == pathKey ? selected.path : selected.protectedToolPath)?.utf8.elementsEqual(path.utf8) == true, ProtectedLauncher.accepts(url),
              isLauncherHelperExecutable(at: url) else { return [] }
        try execution.validate()
        return [VerifiedLauncher(execution: execution, identifier: key, requirement: key,
                                 runtime: .protectedInstallation, name: selected.name, individualToolKey: key == pathKey ? nil : pathKey)]
    }
    guard let code = signedLauncherCode(execution, live: live, seals: seals, onFailure: onFailure),
          !excludedLauncherIdentifiers.contains(code.signer.identifier) else { return [] }
    let (identity, signer, liveHash, runtime) = code
    let identifier = signer.identifier
    let url = URL(fileURLWithPath: execution.path)
    let parents = try settings.parent(for: execution, identity: identity, signer: signer, liveHash: liveHash, runtime: runtime, seals: seals, onFailure: onFailure).map { [$0] } ?? []
    if let signer = ToolLauncher.signer(identifier: identifier), settings.launchers[signer.tool.key] != nil,
       let verified = processSigningInformation(pid: execution.pid, requirement: try requirement(signer.requirement), mode: .launcher),
       verified.matchesRequirement, verified.information[kSecCodeInfoUnique] as? Data == liveHash {
        try execution.validate()
        return parents + [VerifiedLauncher(execution: execution, identifier: identifier, requirement: signer.tool.key,
                                            runtime: runtime, name: signer.tool.rawValue, individualToolKey: identity.key)]
    }
    // Keep the independent identity for explicit helper rules, including denials.
    guard runtime.allowsSecretGateAccess || !parents.isEmpty else { return [] }
    let bundlePath = live.bundleURL.flatMap { $0.pathExtension == "app" ? $0.path : nil }
    if processSigningInformation(pid: execution.pid, requirement: try requirement("anchor apple"), mode: .launcher)?.matchesRequirement == true {
        // Platform command-line utilities are ancestry, not independently enrolled
        // Launchers. In particular, spawning /usr/bin/env must not create authority.
        guard bundlePath != nil else { return parents }
    }
    // A shell is ancestry, not a Launcher. App main executables and standalone
    // Developer ID executables qualify independently; no implicit helper associations.
    return parents + [VerifiedLauncher(execution: execution, identifier: identifier, requirement: identity.key,
                            runtime: runtime, name: identity.executable ?? url.lastPathComponent,
                            legacyRequirement: identity.key == identity.designated ? nil : identity.designated, bundlePath: bundlePath)]
}

public func processArguments(_ pid: Int32) throws -> [String] {
    Array(try processCommandLine(pid).dropFirst())
}

package func processCommandLine(_ pid: Int32) throws -> [String] {
    var bytes = [CChar](repeating: 0, count: 256 * 1024)
    let count = av_process_arguments_data(pid, &bytes, bytes.count)
    guard count > 0 else { throw AuthorizationFailure("Command arguments are unavailable.") }
    return try bytes.withUnsafeBytes { raw in
        var index = 0
        var result: [String] = []
        while index < count {
            let start = index
            while index < count && bytes[index] != 0 { index += 1 }
            guard index < count, result.count < 4096 else { throw AuthorizationFailure("Truncated or excessive arguments.") }
            guard let value = String(data: Data(raw[start..<index]), encoding: .utf8) else { throw AuthorizationFailure("Invalid command encoding.") }
            result.append(value); index += 1
        }
        return result
    }
}

// Task IDs are forgeable narrowing labels; they never establish Launcher identity.
package enum AgentTaskIdentity: Equatable {
    case absent
    case identified(AgentTaskContext)
    case unavailable

    package var context: AgentTaskContext? {
        if case .identified(let task) = self { return task }
        return nil
    }

    init(environment: [String: String]) {
        if environment.isEmpty { self = .absent }
        else if let task = AgentTaskContext(environment: environment) { self = .identified(task) }
        else { self = .unavailable }
    }
}

package func agentTaskContext(for execution: ProcessExecution) throws -> AgentTaskIdentity {
    try execution.validate()
    var environment: [String: String] = [:]
    for provider in AgentProvider.allCases {
        var value = [CChar](repeating: 0, count: 64)
        switch av_process_environment_value(execution.pid, provider.environmentVariable, &value, value.count) {
        case AV_ENV_ABSENT: continue
        case AV_ENV_PRESENT:
            environment[provider.environmentVariable] = String(decoding: value.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        default: return .unavailable
        }
    }
    try execution.validate()
    return AgentTaskIdentity(environment: environment)
}
