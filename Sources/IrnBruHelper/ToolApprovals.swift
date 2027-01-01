import AppKit
import CryptoKit
import LocalAuthentication
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI

struct GateHistory {
    private var events: [GateEvent] = []

    mutating func record(_ event: GateEvent) {
        events.insert(event, at: 0)
        if events.count > 50 { events.removeLast() }
    }

    func events(for gate: String) -> [GateEvent] {
        events.filter { $0.gate == gate }
    }
}

@MainActor final class ToolApprovals {
    fileprivate struct ExecutionVerification {
        let request: ExecutionEvidence.Verification
        let controllers: [ExecutionEvidence.Verification]
    }
    // Signing and AWS issuance revalidate the original settings after approval.
    // Delay the write until their final release check has succeeded.
    @MainActor final class IntermediaryEnrollment {
        var save: (() throws -> Void)?
    }

    struct PreparedRequest {
        var evidence: ExecutionEvidence { verification.request.evidence }
        let redactsRedirects: Bool
        let script: BlessingService.Context
        fileprivate let verification: ExecutionVerification
    }
    private var processDecisions = ProcessDecisions()
    private var sessionFlows: [ProcessExecution: SessionAuthFlow] = [:]
    private var githubFlows: [ProcessExecution: GitHubAuthFlow] = [:]
    struct Pending {
        var enrollment: IntermediaryEnrollment?
        var offer: LauncherIntermediary? {
            launchers.isEmpty ? request.evidence.intermediaryOffer : nil
        }

        var disclosesGitHubToken: Bool {
            request.tool == .gh && request.operation == .use && request.classification == .secretDump
        }
        var githubFlow: GitHubAuthFlow?
        var sessionFlow: SessionAuthFlow?
        var isAuthentication: Bool { githubFlow != nil || sessionFlow != nil }
        var processScope: ProcessDecisions.Scope?
        var reviewRead: ProcessDecisions.Read? { isAuthentication ? nil : processScope?.read }
        var githubUseWindow: ApprovalWindowScope? {
            request.tool == .gh && request.operation == .use ? windowScope : nil
        }
        let gate: String
        let gitSSHNotice: String?
        let launchers: [VerifiedLauncher]
        let task: AgentTaskIdentity
        var approvalReason: String?
        var denialOffered: Bool
        var windowScope: ApprovalWindowScope?
        var signingReview: GPGSigningReview?
        @MainActor var signingKeyName: String? { signingReview?.name }
        var request: CredentialRequest
        let cancellation: RequestCancellation
        let machineRevision: UUID?
        let policyRevision: UUID
        let performOAuth: (() throws -> String?)?
        let script: BlessingService.Context
        let validateContext: () throws -> Void
        let finish: (Result<String?, Error>, Bool) -> Void

        @MainActor mutating func selectSigningKey(_ slot: Int, revision: (String) throws -> UUID?) throws {
            guard let signingReview else { throw AuthorizationFailure("No signing key choice available.") }
            request = try signingReview.select(slot, request: request, revision: revision)
            windowScope?.credential = request.key
            windowScope?.credentialRevision = request.credentialRevision
        }

        var displayLauncher: VerifiedLauncher? { launchers.first ?? request.evidence.launcherBehindIntermediary }
        var denialLaunchers: [VerifiedLauncher] { launchers.isEmpty ? displayLauncher.map { [$0] } ?? [] : launchers }
    }
    private static var history = GateHistory()

    private func record(_ outcome: GateEvent.Outcome, operation: String, evidence: ExecutionEvidence,
                        launcher: VerifiedLauncher?, message: String, id: UUID = UUID()) {
        let command = evidence.kind == .aws ? "\n" + AWSInvocation.historySummary(evidence.arguments) : ""
        let details = message + command + "\n\n" + ApprovalCard.callerDetails(evidence, launcher: launcher)
        let event = GateEvent(id: id, gate: gateID, outcome: outcome, operation: operation,
            launcher: launcher?.name ?? evidence.launcherBehindIntermediary?.name ?? "Unverified Launcher", details: details)
        Self.history.record(event)
    }

    private func failureOutcome(_ error: Error, cancellation: RequestCancellation) -> GateEvent.Outcome {
        if error is RequesterDisconnected || (try? cancellation.validate()) == nil || error is CancellationError { return .cancelled }
        if let error = error as? LAError, [.userCancel, .systemCancel, .appCancel].contains(error.code) { return .cancelled }
        return .error
    }

    private let counts: ApprovalCounts
    let tool: CredentialTool
    let gateID: String
    private let sshKeyName: String?
    let credentialKey: String?
    private let credentials = VaultStore()
    var makeTouchIDContext: () -> LAContext = { LAContext() }
    var machineAuthentication: ((ApprovalTouchID?, String) async throws -> Void)?
    var machineRevision: (() -> UUID)?
    var machineTouchID: (() -> Bool)?
    var requiresTouchID: Bool { machineTouchID?() ?? policy.requireTouchID }
    var currentRevision: UUID { policy.revision }
    private var authenticationRevision: UUID? { tool == .gh ? currentRevision : machineRevision?() }
    let consoleLogin = AWSConsoleLogin()
    func credentialRevision(_ key: String) throws -> UUID? {
        if tool == .keyring {
            return try VaultStore.CredentialService.keyring.store.read(key).map { try JSONDecoder().decode(CredentialValue.self, from: $0).revision }
        }
        if [.az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly, .cf, .gcloud].contains(tool) { return nil } // The adapter compares the complete stored OAuth record at release.
        if tool == .aws, let profile = AWSProfiles.name(forKey: key), let revision = try consoleLogin.revision(profile) { return revision }
        return try load(key)?.revision
    }
    func storedAWSProfiles() throws -> Set<String> {
        Set(try credentials.names().compactMap { AWSProfiles.name(forKey: $0) })
    }
    func awsProfiles() async throws -> Data {
        let profiles = try await Task.detached { try AWSProfiles.load() }.value
        var accessKeys: [String: SecretSummary] = [:]
        for entry in try credentials.secretSummaries(accountPrefix: AWSProfiles.prefix) {
            if let name = AWSProfiles.name(forKey: entry.name) { accessKeys[name] = entry }
        }
        let console = try VaultStore.CredentialService.awsLogin.store.secretSummaries()
        let sso = try VaultStore.CredentialService.awsSSO.store.secretSummaries()
        return try JSONEncoder().encode(profiles.rows(stored: Set(accessKeys.keys), consoleProfiles: Set(console.map(\.name)),
            accessKeys: accessKeys, consoleSessions: Dictionary(console.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }),
            ssoSessions: Dictionary(sso.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })))
    }
    func importAWS(profile: String, digest: String) async throws {
        let key = try AWSProfiles.key(profile)
        let revision = try credentialRevision(key)
        let profiles = try await Task.detached { try AWSProfiles.load() }.value
        guard try profiles.digest(profile) == digest, try credentialRevision(key) == revision else {
            throw AuthorizationFailure("AWS profile changed. Refresh and review the import again.")
        }
        try await storeAWS(String(decoding: JSONEncoder().encode(profiles.credential(profile)), as: UTF8.self), profile: profile)
    }
    func deleteAWS(profile: String) async throws {
        let key = try AWSProfiles.key(profile)
        if let startupError { throw startupError }
        guard tool == .aws, !stopped, let revision = try credentialRevision(key) else {
            throw AuthorizationFailure("Protected AWS credentials unavailable.")
        }
        let authenticationRevision = machineRevision?()
        try await authenticate()
        guard !stopped, authenticationRevision == machineRevision?(), try credentialRevision(key) == revision else {
            throw AuthorizationFailure("AWS credential or authentication settings changed.")
        }
        if try consoleLogin.revision(profile) != nil { try consoleLogin.logout(profile) }
        else { try credentials.delete(key) }
    }
    func storeAWS(_ value: String, profile: String) async throws {
        let key = try AWSProfiles.key(profile)
        if let startupError { throw startupError }
        guard !stopped else { throw AuthorizationFailure("Approval service stopped.") }
        guard tool == .aws, let data = value.data(using: .utf8) else { throw AuthorizationFailure("Invalid AWS credential.") }
        let revision = try credentialRevision(key)
        guard try consoleLogin.revision(profile) == nil else { throw AuthorizationFailure("Sign out of the AWS console profile before storing access keys.") }
        let authenticationRevision = machineRevision?()
        let profiles = try await Task.detached { try AWSProfiles.load() }.value
        guard let row = profiles.rows(stored: [profile]).first(where: { $0.name == profile }), row.canStore else {
            throw AuthorizationFailure("This profile uses a role or unsupported provider. Store access keys in its source profile instead.")
        }
        let parsed = try JSONDecoder().decode(AWSCredentials.self, from: data)
        guard !parsed.accessKeyID.isEmpty, !parsed.accessKeyID.hasPrefix("ASIA"), !parsed.secretAccessKey.isEmpty, parsed.sessionToken == nil,
              parsed.expiration == nil, data.count <= 16384 else { throw AuthorizationFailure("Expected a long-lived AWS access key pair.") }
        try await authenticate()
        guard !stopped, authenticationRevision == machineRevision?(), try credentialRevision(key) == revision else { throw AuthorizationFailure("AWS credential or authentication settings changed.") }
        try credentials.write(JSONEncoder().encode(CredentialValue(value: value)), account: key)
    }
    private let policyAccount: String
    private let policyStore = VaultStore(service: "dev.mxcl.irnbru.gate-policy")
    // The base GitHub policy still owns machine authentication. Never use a
    // tool-wide launcher rule as the fallback for a credential.
    private var credentialPolicies: [String: GateConfiguration] = [:]
    private(set) var gatePreset: Paranoia
    private(set) var packagePolicyRevision = UUID()
    private var hasStoredPolicy = false
    private var initialPolicies: [String: GateConfiguration] = [:]
    private var credentialAccount: String { "credentials/" + tool.rawValue }

    func policy(for id: String) -> GateConfiguration {
        guard tool.hasCredentialGates else { return policy }
        if let saved = credentialPolicies[id] ?? initialPolicies[id] { return saved }
        let initial = GateConfiguration(defaultAccess: gatePreset.defaultAccess(for: tool))
        initialPolicies[id] = initial
        return initial
    }

    func policies(in settings: LauncherSettings) -> [String: GateConfiguration] {
        guard tool.hasCredentialGates else { return [gateID: policy] }
        var result = credentialPolicies
        for prefs in settings.launchers.values {
            for id in prefs.toolReferences where tool.ownsCredentialGate(id) {
                result[id] = policy(for: id)
            }
        }
        return result
    }

    func gatePolicy(_ id: String, in settings: LauncherSettings) -> GateConfiguration {
        policy(for: id).includingEnrollments(in: settings, gate: id)
    }

    private func requestGate(key: String, chain: AWSProfileChain?) throws -> String {
        guard tool.hasCredentialGates else { return gateID }
        var identity = key
        if tool == .gh {
            // The host default follows the named slot only while the two
            // tokens still match uniquely. Never authorize from cached UI labels.
            let keys = try credentials.names().filter { $0 == key || $0.hasPrefix(key + "_") }
            if keys.count > 1 {
                let rows = GitHubAccountRow.inventory(keys: keys) { try? self.load($0)?.value }
                identity = rows.first { $0.credentialKeys.contains(key) }?.key ?? key
            }
        }
        return try tool.credentialGate(key: identity, awsChain: chain)
    }
    private func launcherCandidates(_ evidence: ExecutionEvidence) -> [VerifiedLauncher] {
        tool == .ssh ? evidence.launchers : provenance.resolve(evidence)
    }
    func resolvedLaunchers(_ evidence: ExecutionEvidence, gate: String? = nil) -> [VerifiedLauncher] {
        let candidates = launcherCandidates(evidence)
        return tool == .gpg ? candidates : gatePolicy(gate ?? gateID, in: evidence.settings).orderedLaunchers(candidates)
    }
    func rememberSigningLauncher(_ evidence: ExecutionEvidence) {
        provenance.remember(evidence, launchers: resolvedLaunchers(evidence))
    }
    private var provenance = RetainedProvenance()
    private var denials: [String: LauncherDenials] = [:]
    private var windows: ApprovalWindows
    private var reviewWindows: ApprovalWindows

    struct ReviewWindow {
        let scope: ApprovalWindowScope
        let generation: UUID
        let summary: ApprovalSummary
    }

    func reviewWindow(evidence: ExecutionEvidence, action: String, subject: String, revision: UUID?, binding: [String]) throws -> ReviewWindow? {
        guard rememberApprovals, !stopped, let launcher = evidence.launchers.first,
              evidence.admitsApprovalWindow(launcher, legacyRule: nil),
              let task = try? agentTaskContext(for: evidence.target), task != .unavailable else { return nil }
        var scope = ApprovalWindowScope(launcher: launcher, gate: action, policyRevision: policy.revision,
            machineRevision: machineRevision?(), launcherSettingsRevision: evidence.settings.revision,
            task: task.context, classification: .localWrite, credential: subject, credentialRevision: revision,
            awsChain: nil, destinations: [])
        scope.endpoint = .init(evidence)
        scope.commandDigest = Data(SHA256.hash(data: try JSONEncoder().encode(binding)))
        var summary = ApprovalSummary(id: UUID(), title: action, credential: subject, launcher: launcher.name,
            classification: action, details: "", remembersApproval: true, canDenyTwoMinutes: false)
        summary.approvalDuration = reviewWindows.duration
        summary.describeLauncher(launcher)
        return ReviewWindow(scope: scope, generation: windowGeneration, summary: summary)
    }

    private func current(_ ticket: ReviewWindow) -> Bool {
        rememberApprovals && ticket.generation == windowGeneration && ticket.scope.policyRevision == policy.revision &&
            ticket.scope.machineRevision == machineRevision?()
    }

    func matchingReview(_ ticket: ReviewWindow?) -> UUID? {
        guard let ticket, current(ticket) else { return nil }
        return reviewWindows.matching(ticket.scope)
    }

    func renewReview(_ id: UUID) {
        reviewWindows.renew(id)
        publishWindows()
    }

    func openReview(_ ticket: ReviewWindow?) {
        guard let ticket, current(ticket) else { return }
        let scope = ticket.scope
        let title = "\(scope.launcher.name) (PID \(scope.launcher.execution.pid)) · \(scope.gate) · \(scope.credential)"
        reviewWindows.open(scope, title: title)
        publishWindows()
    }

    private func authGrants() -> [ActiveGrant] {
        let now = ContinuousClock.now
        githubFlows = githubFlows.filter { client, flow in
            guard let deadline = flow.deadline, deadline > now else { return false }
            return (try? client.validate()) != nil
        }
        sessionFlows = sessionFlows.filter { client, flow in
            guard let deadline = flow.deadline, deadline > now else { return false }
            return (try? client.validate()) != nil
        }
        let sessions = sessionFlows.values.compactMap { flow -> ActiveGrant? in
            guard let deadline = flow.deadline else { return nil }
            return ActiveGrant(id: flow.id, title: flow.tool.title + " " + flow.action.button + " · " + flow.profile
                + " (PID " + String(flow.binding.evidence.target.pid) + ")", task: flow.binding.task.context,
                remaining: Int(now.duration(to: deadline).components.seconds) + 1)
        }
        return sessions + githubFlows.values.compactMap { flow in
            guard let deadline = flow.deadline else { return nil }
            return ActiveGrant(id: flow.id, title: "gh auth " + flow.plan.command.rawValue + " · " + flow.plan.current.name
                + " (PID " + String(flow.evidence.target.pid) + ")", task: flow.task.context,
                remaining: Int(now.duration(to: deadline).components.seconds) + 1)
        }
    }

    private func publishWindows() {
        grantsChanged(windows.activeGrants() + reviewWindows.activeGrants() + authGrants())
    }

    private var windowGeneration = UUID()
    private var rememberApprovals: Bool
    private(set) var launcherPaths: [String: String] = [:]
    var launcherNames: [String: String] = [:]
    private var stopped = false
    var grantsChanged: ([ActiveGrant]) -> Void = { _ in }
    private(set) var policy = GateConfiguration()
    private var startupError: Error?
    private var pending: [UUID: Pending] = [:]
    private var order: [UUID] = []
    private var editors: [UUID: GateEditor] = [:]
    private var cards: [UUID: ApprovalCard] = [:]
    private var timer: Timer?
    var isAvailable: Bool { startupError == nil }
    var openDetails: (UUID) -> Void = { _ in }

    init(tool: CredentialTool = .gh, sshCredential: SSHAgentCredential? = nil, counts: ApprovalCounts = .shared) {
        let defaults = try? KeychainDefaults.load()
        gatePreset = defaults?.gatePreset ?? .paranoid
        rememberApprovals = defaults?.rememberApprovals ?? false
        windows = ApprovalWindows(duration: defaults?.approvalDuration ?? .standard)
        reviewWindows = ApprovalWindows(duration: windows.duration)
        self.counts = counts
        self.tool = tool; self.credentialKey = sshCredential?.secretName
        sshKeyName = sshCredential?.name
        gateID = sshCredential?.gateID ?? tool.rawValue
        // Existing SSH policies are stored under the original Keychain account names.
        policyAccount = sshCredential.map { $0.id == "legacy" ? "ssh-agent/AV_SSH_CREDENTIAL" : "ssh-agent/AV_SSH_CREDENTIAL_" + $0.id } ?? tool.rawValue
        policy = GateConfiguration(defaultAccess: gatePreset.defaultAccess(for: tool))
        do {
            let settings = try LauncherSettings.loadUpgradingSelections()
            if tool != .gpg, !tool.hasCredentialGates || tool == .gh, let data = try policyStore.read(policyAccount) {
                policy = try JSONDecoder().decode(GateConfiguration.self, from: data)
                hasStoredPolicy = true
                let old = policy
                policy.upgradeLauncherKeys(in: settings)
                if policy != old {
                    try policy.validate()
                    if tool == .ssh { try policy.validateSSH() }
                    try policyStore.write(JSONEncoder().encode(policy), account: policyAccount)
                }
            }
            if tool.hasCredentialGates, let data = try policyStore.read(credentialAccount) {
                credentialPolicies = try JSONDecoder().decode([String: GateConfiguration].self, from: data)
                for (id, saved) in credentialPolicies {
                    guard tool.ownsCredentialGate(id) else { throw AuthorizationFailure("Invalid stored credential gate.") }
                    try saved.validate()
                }
            }
            try policy.validate()
            if tool == .ssh { try policy.validateSSH() }
        } catch { startupError = error }
        let expiryTimer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
        timer = expiryTimer
        RunLoop.main.add(expiryTimer, forMode: .common)
    }
    func prepareRequest(_ request: ExecutionEvidence.Verification, redactsRedirects: Bool = false, gitSSH: GitSSHOperation? = nil) async throws -> PreparedRequest {
        let script = try await BlessingService.shared.captureContext(for: request.evidence, gitSSH: gitSSH, seals: request.seals)
        let controllers = try await script.verifyControllers()
        return PreparedRequest(redactsRedirects: redactsRedirects, script: script, verification: ExecutionVerification(request: request, controllers: controllers))
    }

    func submit(operation: CredentialOperation, key: String, prepared: PreparedRequest, proposed: String?, cancellation: RequestCancellation, enrollment: IntermediaryEnrollment? = nil, awsChain: AWSProfileChain? = nil, gcloudContext: GcloudContext? = nil, cfContext: CloudflareContext? = nil, flyContext: FlyContext? = nil, cloudContext: CloudSessionContext? = nil, sessionRecord: Data? = nil, performOAuth: (() throws -> String?)? = nil, gitSSH: GitSSHOperation? = nil, gitSSHNotice: String? = nil, gitReviewReason: String? = nil, sshContext: String? = nil, signingReview: GPGSigningReview? = nil, automaticSigner: String? = nil, serviceGeneration: UUID? = nil, validateContext: @escaping () throws -> Void = {},
                notify: () -> Void, finish: @escaping (Result<String?, Error>, Bool) -> Void) throws {
        let verification = prepared.verification
        let evidence = verification.request.evidence
        var launchers: [VerifiedLauncher] = []
        var operationTitle = "Credential " + operation.rawValue
        var failure: GateEvent.Outcome?
        do {
            if let startupError { throw startupError }
            guard pending.count < 64 else { throw AuthorizationFailure("Approval queue is full.") }
            guard tool != .ssh || key == credentialKey else { throw AuthorizationFailure("Wrong SSH key gate.") }
            guard [.keyring, .az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly, .cf, .gcloud].contains(tool) == (performOAuth != nil) else { throw AuthorizationFailure("Invalid credential adapter.") }
            let revision = try credentialRevision(key)
            if tool == .gpg {
                guard let signingReview, signingReview.selected.account == key, signingReview.selected.revision == revision else {
                    throw AuthorizationFailure("Signing key changed. Retry signing.")
                }
            }
            let request = try CredentialRequest(operation: operation, key: key, credentialRevision: revision, evidence: evidence, proposedValue: proposed, tool: tool, awsChain: awsChain, gcloudContext: gcloudContext, cfContext: cfContext, flyContext: flyContext, cloudContext: cloudContext, gitSSH: gitSSH, sshContext: sshContext, redactsGitHubRedirects: prepared.redactsRedirects)
            operationTitle = Self.operationTitle(request)
            try cancellation.validate()
            if ![.keyring, .az, .doctl, .vercel, .firebase, .hog, .supabase, .railway, .fly, .cf, .gcloud].contains(tool) && operation == .use && revision == nil && !(tool == .aws && (awsChain?.sso != nil || awsChain?.consoleLogin == true)) { throw AuthorizationFailure("not found") }
            guard !stopped else { throw AuthorizationFailure("Approval service stopped.") }
            let scopeID = try requestGate(key: key, chain: awsChain)
            let effectivePolicy = gatePolicy(scopeID, in: evidence.settings)
            launchers = resolvedLaunchers(evidence, gate: scopeID)
            var sshApprovalReason = gitReviewReason
            for launcher in launchers {
                launcherNames[launcher.requirement] = launcher.name
                launcherPaths[launcher.requirement] = launcher.bundlePath ?? launcher.execution.path
            }
            let task = try agentTaskContext(for: evidence.target)
            let script = prepared.script
            try verification.request.validateCurrent(evidence)
            try script.validate(using: verification.controllers)
            let scriptDecision = operation == .use ? script.decision(tool == .keyring ? "keyring/" + key : gateID, request.classification) : (script.scoped ? .approvalRequired : .ordinaryPolicy)
            let evaluation: (decision: GateDecision, reason: String?)
            if tool == .gpg {
                let signers = launchers.filter { $0.requirement == automaticSigner }
                if signers.contains(where: { evidence.admitsLauncher($0) }) {
                    evaluation = (.allow, nil)
                } else if let signer = signers.first {
                    evaluation = (.approvalRequired, evidence.launcherAdmissionFailure(signer))
                } else {
                    let reason = launchers.isEmpty
                        ? evidence.launcherInheritanceBlocked ?? "IrnBru couldn’t verify a launcher for this signing request."
                        : "Automatic signing with this key requires a matching launcher assignment."
                    evaluation = (.approvalRequired, reason)
                }
            } else {
                let gitPermission = gitSSH.map { script.decision("git-ssh", $0.classification) } ?? .ordinaryPolicy
                evaluation = effectivePolicy.evaluation(for: request, launchers: launchers, gitPermission: gitPermission)
                if gitSSH != nil { sshApprovalReason = evaluation.reason }
            }
            let decision = evaluation.decision
            let denialReason = decision == .deny
                ? evaluation.reason ?? "Review the denial under " + tool.title + " → Execution Control in IrnBru."
                : nil
            var entry = Pending(gate: scopeID, gitSSHNotice: gitSSHNotice, launchers: launchers, task: task, denialOffered: false, windowScope: nil, signingReview: signingReview, request: request,
                cancellation: cancellation, machineRevision: authenticationRevision, policyRevision: effectivePolicy.revision, performOAuth: performOAuth,
                script: script, validateContext: validateContext, finish: finish)
            entry.enrollment = enrollment
            entry.processScope = ProcessDecisions.scope(entry, aws: awsChain,
                destinations: [gcloudContext?.account, gcloudContext?.project, gcloudContext?.billing_project,
                               cfContext?.profile, cfContext?.account, cfContext?.zone, cfContext?.operation,
                               flyContext?.app, flyContext?.command, cloudContext?.profile],
                service: serviceGeneration, redactsRedirects: prepared.redactsRedirects, session: sessionRecord)
            if let client = entry.processScope?.client, processDecisions.denies(client) {
                failure = .denied
                counts.record(.automaticDenial)
                throw AuthorizationFailure("You denied this command. Run it again to request approval.")
            }
            let timedDenial = denials[entry.gate]?.matching(launchers: entry.denialLaunchers, classification: request.classification)
            let intermediaryDenial: String?
            if tool != .gpg, launchers.isEmpty, let launcher = entry.displayLauncher {
                let review = effectivePolicy.evaluation(for: request, launchers: [launcher])
                intermediaryDenial = review.decision == .deny ? review.reason : nil
            } else { intermediaryDenial = nil }
            if let denialReason = denialReason ?? intermediaryDenial ?? timedDenial.map({
                request.classificationExplanation + " " + $0.message(for: tool)
            }) {
                failure = .denied
                counts.record(.automaticDenial)
                throw AuthorizationFailure(denialReason)
            }
            let canGroup = rememberApprovals && task != .unavailable && evidence.launcherVerificationFailure == nil
                && !evidence.exceedsIntermediaryLimit && !script.scoped && script.processes.isEmpty
                && (!launchers.isEmpty || entry.offer != nil)
            if performOAuth != nil {
                let active = sessionFlows.removeValue(forKey: evidence.target)
                defer { if active != nil { publishWindows() } }
                if canGroup, let step = SessionAuthFlow(entry, session: sessionRecord) {
                    if let active, active.accepts(step, operation: operation) {
                        try finishSessionStep(entry, flow: active, verification: verification, human: false)
                        return
                    }
                    if operation == .use {
                        entry.sessionFlow = step
                        enqueue(entry, notify: notify)
                        return
                    }
                }
            }
            let githubWords = tool == .gh ? ghCommandWords(evidence.arguments) : []
            if githubWords.first == "auth", githubWords.count >= 2,
               GitHubAuthFlow.Command(rawValue: githubWords[1]) != nil {
                // Take before use. A failed or unexpected step must never leave a
                // reusable decision behind, even if gh ignores the keyring error.
                let active = githubFlows.removeValue(forKey: evidence.target)
                defer { if active != nil { publishWindows() } }
                if canGroup {
                    if let active, active.matches(entry), try currentAuthFlow(active),
                       let next = active.next(operation, key: key, proposed: proposed) {
                        try finishAuthStep(entry, flow: active, next: next, verification: verification, human: false)
                        return
                    }
                    if let plan = GitHubAuthFlow.Plan(request, labels: GitHubAccount.githubAccounts()) {
                        let flow = try makeAuthFlow(plan, entry: entry)
                        if flow.next(operation, key: key, proposed: proposed) != nil {
                            entry.githubFlow = flow
                            entry.denialOffered = false
                            enqueue(entry, notify: notify)
                            return
                        }
                    }
                }
                // Unsupported, ambiguous or out-of-order operations are reviewed individually.
                entry.approvalReason = "Only this credential request can be approved."
                entry.processScope = entry.processScope.map { .init(client: $0.client, read: nil) }
                enqueue(entry, notify: notify)
                return
            }
            if operation == .save, let proposed, let change = entry.processScope?.change,
               let release = processDecisions.takeRenewal(change) {
                let original = try tool == .gh ? load(key).map { Data($0.value.utf8) } : sessionRecord
                if let original, SHA256.hash(data: original) == release.original,
                   CredentialRenewal.permits(tool, from: original, to: Data(proposed.utf8)) {
                    let written = tool == .gh ? CredentialValue(value: proposed) : nil
                    let result = try fulfill(entry, verification: verification, written: written)
                    if rememberApprovals {
                        processDecisions.renewed(release, revision: written?.revision, value: proposed)
                    }
                    counts.record(.automaticApproval)
                    record(.allowed, entry: entry, title: "Session renewal", message: "Renewed the session for this authorized command.")
                    finish(.success(result), false)
                    return
                }
            }
            if evidence.launcherVerificationFailure == nil, sshApprovalReason == nil,
               scriptDecision.allowsAutomatically(ordinaryDecision: decision, exceedsIntermediaryLimit: evidence.exceedsIntermediaryLimit) {
                let result = try fulfill(entry, verification: verification)
                counts.record(.automaticApproval)
                record(.allowed, entry: entry, message: "Allowed automatically.")
                finish(.success(result), false); return
            }
            if rememberApprovals, request.classification.permitsApprovalWindow, task != .unavailable, gitReviewReason == nil,
               let launcher = entry.launchers.first,
               gitSSH == nil || evidence.admitsLauncher(launcher),
               evidence.admitsApprovalWindow(launcher, legacyRule: effectivePolicy.launchers[launcher.requirement]) {
                var scope = ApprovalWindowScope(launcher: launcher, gate: scopeID, policyRevision: effectivePolicy.revision,
                    machineRevision: entry.machineRevision, launcherSettingsRevision: evidence.settings.revision,
                    task: task.context, classification: request.classification, credential: key, credentialRevision: revision,
                    awsChain: awsChain, destinations: [gcloudContext?.project, gcloudContext?.billing_project, cfContext?.account, cfContext?.zone])
                try scope.bindOperation(request)
                scope.serviceGeneration = serviceGeneration
                scope.scriptProcesses = script.processes
                scope.scriptRevisions = script.revisions
                entry.windowScope = scope
                if let window = windows.matching(scope) {
                    let result = try fulfill(entry, verification: verification)
                    if operation != .use {
                        do { windows.updateCredentialRevision(for: window, to: try credentialRevision(key)) }
                        catch { closeApprovalWindows() }
                    }
                    windows.renew(window)
                    publishWindows()
                    counts.record(.automaticApproval)
                    record(.allowed, entry: entry, message: "Allowed by a temporary approval.")
                    finish(.success(result), false); return
                }
            }
            if rememberApprovals, let read = entry.processScope?.read, processDecisions.allows(read) {
                let result = try fulfill(entry, verification: verification)
                counts.record(.automaticApproval)
                record(.allowed, entry: entry, message: "Reused approval for this command.")
                finish(.success(result), false)
                return
            }
            entry.denialOffered = tool != .gpg && (launchers.first.map { denials[scopeID, default: LauncherDenials()].presented($0.requirement) } ?? false)
            entry.approvalReason = sshApprovalReason ?? evaluation.reason
            if sshApprovalReason == nil, scriptDecision == .approvalRequired {
                entry.approvalReason = operation == .use && request.classification == .unknown
                    ? "Blessed Scripts require approval for unknown operations."
                    : "This operation falls outside the permissions verified for this script execution."
            }
            if let failure = evidence.launcherVerificationFailure { entry.approvalReason = failure }
            enqueue(entry, notify: notify)
        } catch {
            record(failure ?? failureOutcome(error, cancellation: cancellation), operation: operationTitle,
                evidence: evidence, launcher: launchers.first, message: error.localizedDescription)
            throw error
        }
    }
    private var githubInventory: (credentials: [SecretSummary], rows: [GitHubAccountRow], expires: Date)?
    private lazy var githubTrackingSince: Date = {
        let defaults = UserDefaults.standard
        if let date = defaults.object(forKey: "githubAuthTokenTrackingSince") as? Date { return date }
        let date = Date()
        defaults.set(date, forKey: "githubAuthTokenTrackingSince")
        return date
    }()
    private var githubTokenReturns: [String: Int] {
        UserDefaults.standard.dictionary(forKey: "githubAuthTokenReturnsByKey") as? [String: Int] ?? [:]
    }
    func recordGitHubTokenReturn(for key: String) {
        _ = githubTrackingSince
        var counts = githubTokenReturns
        counts[key, default: 0] += 1
        UserDefaults.standard.set(counts, forKey: "githubAuthTokenReturnsByKey")
    }
    var historyEvents: [GateEvent] { Self.history.events(for: gateID) }
    // Keep each caller independently cancelable and revalidate it before release.
    // A read being authenticated has left order but still owns the prompt.
    private var reviewOrder: [UUID] {
        guard rememberApprovals, !order.isEmpty else { return order }
        let deciding = pending.filter { !order.contains($0.key) }.values
        var seen = deciding.compactMap(\.reviewRead)
        var githubWindows = deciding.compactMap(\.githubUseWindow)
        return order.filter { id in
            guard let entry = pending[id] else { return false }
            if let read = entry.reviewRead, seen.contains(read) || recheckingReads.contains(read) { return false }
            // A timed decision can cover separate gh processes. Keep siblings
            // queued through verification, or show the next one after Allow Once.
            if let scope = entry.githubUseWindow {
                guard !githubWindows.contains(scope), !windows.allows(scope) else { return false }
                githubWindows.append(scope)
            }
            if let read = entry.reviewRead { seen.append(read) }
            return true
        }
    }
    private var recheckingReads: [ProcessDecisions.Read] = []
    var pendingSummaries: [ApprovalSummary] { reviewOrder.compactMap { pending[$0].map(summary) } }

    func snapshot(for selection: String? = nil) throws -> Data {
        let summaries = pendingSummaries
        let github = tool == .gh ? try credentials.secretSummaries(accountPrefix: "GH_TOKEN_") : nil
        var profiles: [String: SecretSummary] = [:]
        let names: [String]
        if [.gcloud, .cf, .doctl, .hog, .supabase, .vercel].contains(tool), let service = tool.oauthService {
            for entry in try service.store.secretSummaries() {
                if let profile = service.profileName(entry.name) { profiles[profile] = entry }
            }
            names = profiles.keys.sorted()
        } else if let service = tool.oauthService {
            names = try service.store.names().compactMap(service.profileName)
        } else { names = try github?.map(\.name) ?? credentials.names().filter { tool == .aws ? AWSProfiles.name(forKey: $0) != nil : tool == .gpg ? GPGConfiguration.slot(forAccount: $0) != nil : $0 == credentialKey } }
        let settings = try LauncherSettings.load()
        let selected = selection ?? gateID
        var presented = tool.hasCredentialGates && selected == gateID
            ? policy(for: gateID) : gatePolicy(selected, in: settings)
        presented.requireTouchID = requiresTouchID
        var snapshot = ApprovalSnapshot(requests: summaries, credentials: names, policy: presented, error: startupError?.localizedDescription)
        snapshot.selectedGate = selected
        snapshot.authenticationRevision = policy.revision
        if tool.hasCredentialGates {
            for entry in pending.values {
                snapshot.requestPolicies[entry.request.id] = gatePolicy(entry.gate, in: entry.request.evidence.settings)
            }
        }
        snapshot.history = historyEvents
        snapshot.profileCredentials = profiles.isEmpty ? nil : profiles
        if let github {
            if githubInventory?.credentials != github || githubInventory?.expires ?? .distantPast <= Date() {
                let rows = GitHubAccountRow.inventory(keys: names) { key in try? self.load(key)?.value }
                githubInventory = (github, rows, Date().addingTimeInterval(60))
            }
            snapshot.githubAccounts = githubInventory?.rows
            snapshot.githubCredentials = github
            snapshot.githubTrackingSince = githubTrackingSince
            snapshot.githubTokenReturns = githubTokenReturns.filter { names.contains($0.key) }
        }
        snapshot.grants = (windows.activeGrants() + authGrants()).summaries()
        snapshot.denials = denials[selected]?.active() ?? []; snapshot.launcherNames = launcherNames
        let listed = settings.launchers.filter { $0.value.toolReferences.contains(selected) }
        snapshot.launcherSettingsRevision = settings.revision
        snapshot.listedLaunchers = Set(listed.keys)
        snapshot.launcherNames.merge(listed.mapValues(\.name)) { _, name in name }
        return try JSONEncoder().encode(snapshot)
    }
    private static func operationTitle(_ r: CredentialRequest) -> String {
        r.tool == .ssh ? (r.gitSSH?.title ?? "SSH Authentication") : r.operation == .use ? operationClassificationTitle(r.classification) : "Credential \(r.operation.rawValue)"
    }

    private func windowProfile(_ entry: Pending) -> String {
        if let git = entry.request.gitSSH { return "\(git.destination) \(git.repository)" }
        guard tool == .gh else {
            return sshKeyName ?? entry.signingKeyName ?? entry.windowScope?.awsChain?.selected.name ?? summary(entry).credential
        }
        // The gate already resolves a host-default alias. Only look up its display label.
        let key = String(entry.gate.dropFirst(tool.rawValue.count + 1))
        if let inventory = githubInventory, inventory.expires > Date(),
           let row = inventory.rows.first(where: { $0.key == key }) {
            return row.title
        }
        return GitHubAccountRow.inventory(keys: [key]) { _ in nil }.first?.title ?? entry.request.key
    }

    private func windowAccess(_ request: CredentialRequest) -> String {
        if let git = request.gitSSH { return git.windowTitle }
        if tool == .gpg { return "GPG signing" }
        guard request.operation == .use, tool != .ssh else { return Self.operationTitle(request) }
        switch request.classification {
        case .mutating: return "Write"
        case .secretDump: return tool == .aws ? "Elevated Secret Application" : "Secret Disclosure"
        default: return Self.operationTitle(request)
        }
    }

    private func record(_ outcome: GateEvent.Outcome, entry: Pending, title: String? = nil, message: String) {
        var details = message
        if outcome == .denied || (entry.request.tool == .aws && entry.request.classification == .unknown) {
            details += "\n" + entry.request.classificationExplanation
            if outcome == .denied, let reason = entry.approvalReason { details += "\n" + reason }
        }
        let operation = title ?? entry.signingKeyName.map { "GPG signing · " + $0 } ?? Self.operationTitle(entry.request)
        record(outcome, operation: operation, evidence: entry.request.evidence,
            launcher: entry.launchers.first, message: details, id: entry.request.id)
    }

    func summary(_ entry: Pending) -> ApprovalSummary {
        let r = entry.request
        let command = r.safeFlyCommand.map { String($0.dropFirst("flyctl ".count)) } ?? (tool == .cf ? "(see verified command below)" : redactedAuthorizationArguments(tool: tool.rawValue, arguments: r.evidence.arguments).joined(separator: " "))
        let effect = tool == .gpg ? "Each approval permits a detached OpenPGP signature. A matching window can authorize signatures for other payloads. Git receives the signature, never the private key." : tool == .ssh ? "Each matching request permits an SSH authentication signature. The client receives no private key. Authentication may grant remote writes; key names do not restrict destinations." : r.operation == .use ? "Approving gives this Target control of the credential in its memory." : r.operation == .save ? "Approving stores the credential supplied by this Target in IrnBru's private Keychain." : "Approving removes this credential from IrnBru's private Keychain."
        let title = entry.sessionFlow?.title ?? entry.githubFlow?.plan.title ?? (tool == .keyring ? "Allow Keyring credential " + r.operation.rawValue + "?" : tool.usesCloudSession ? "Allow "+tool.title+" credential "+r.operation.rawValue+"?" : tool == .fly ? "Allow Fly credential \(r.operation.rawValue)?" : tool == .cf ? "Allow Cloudflare credential \(r.operation.rawValue)?" : tool == .gcloud ? "Allow Google Cloud credential \(r.operation.rawValue)?" : tool == .gpg ? "Allow GPG signing?" : tool == .ssh ? "Allow SSH authentication?" : tool == .aws ? (r.classification == .secretDump ? "Use elevated AWS authority?" : "Allow AWS credential use?") : r.operation == .save ? "Save GitHub credential?" : r.operation == .delete ? "Delete GitHub credential?" : r.classification == .secretDump ? "Disclose GitHub token?" : "Allow GitHub credential use?")
        let credential = r.awsProfileDisplayName ?? CloudSessionContext.profile(forKey: r.key) ?? r.key
        let credentialLabel = entry.signingKeyName.map { "Signing key: " + $0 } ?? "Credential: " + credential
        let gitDetails = r.gitSSH.map { "Destination: \($0.destination)\nRepository: \($0.repository)\nService: \($0.service)" } ?? entry.gitSSHNotice
        var summary = ApprovalSummary(id: r.id, title: r.gitSSH.map { "Allow " + $0.title + " over SSH?" } ?? title, credential: tool == .fly ? FlyContext.app(forKey: r.key) ?? r.key : tool == .cf ? CloudflareContext.profile(forKey: r.key) ?? r.key : tool == .gcloud ? GcloudContext.account(forKey: r.key) ?? r.key : credential,
            launcher: entry.displayLauncher?.name ?? "Unverified Launcher",
            classification: entry.isAuthentication ? "Account authentication" : Self.operationTitle(r),
            details: (gitDetails.map { $0 + "\n\n" } ?? "") + "\(credentialLabel)\nCommand: \(tool.rawValue) \(command)\n\n\(ApprovalCard.callerDetails(r.evidence, launcher: entry.launchers.first))\n\n\(effect)\n\(r.context)\(r.operation == .use && r.classification == .unknown ? " This command is unclassified and may disclose the token." : "")",
            remembersApproval: entry.windowScope != nil, canDenyTwoMinutes: entry.denialOffered)
        if tool != .cf { summary.command = tool.rawValue + " " + command }
        if tool == .ssh, r.gitSSH == nil, let scope = entry.windowScope {
            let caller = scope.task.map { "\($0.provider.taskLabel) \($0.abbreviatedID) in \(scope.launcher.name)" } ?? scope.launcher.name
            var notice = "With timed approval, \(caller) can use \(sshKeyName ?? r.key) to authenticate to any host that accepts this key. Connections can stay open afterward."
            if scope.task == nil {
                notice += " Other chats using this launcher process without a task ID can share this approval."
            }
            summary.sshKeyWindowNotice = notice
        }
        summary.reusesCommandRead = rememberApprovals && entry.processScope?.read != nil
        summary.gitSSHDetails = gitDetails
        summary.gitPushWindow = r.gitSSH?.isPush
        // Save/delete, SSH and script reasons must not obscure the one-time limit.
        let limit = r.evidence.exceedsIntermediaryLimit ? r.evidence.launcherInheritanceBlocked : nil
        let unknown = r.operation == .use && r.classification == .unknown ? r.classificationExplanation : nil
        let reasons = [limit, unknown, entry.approvalReason == limit ? nil : entry.approvalReason].compactMap { $0 }
        summary.approvalReason = reasons.isEmpty ? nil : reasons.joined(separator: " ")
        summary.signingKeyName = entry.signingKeyName
        if let review = entry.signingReview, !review.choices.isEmpty {
            summary.signingKeys = review.choices
            summary.signingSlot = review.selected.slot
        }
        if let flow = entry.githubFlow {
            summary.authenticationAction = flow.plan.command.action
            summary.approvalReason = flow.plan.explanation
            summary.reusesCommandRead = false
        }
        if let flow = entry.sessionFlow {
            summary.authenticationAction = flow.action.button
            summary.approvalReason = flow.explanation
            summary.reusesCommandRead = false
        }
        summary.launcherRequirement = entry.launchers.first?.requirement
        summary.configurableParents = tool == .gpg || entry.isAuthentication ? nil : r.evidence.configurableParents
        summary.gatePolicyHint = r.gatePolicyHint
        summary.describeLauncher(entry.displayLauncher)
        summary.approvalDuration = windows.duration
        summary.disclosesGitHubToken = entry.disclosesGitHubToken
        if entry.offer != nil {
            if summary.approvalReason == r.evidence.launcherInheritanceBlocked { summary.approvalReason = nil }
        }
        summary.appleSignedIntermediary = entry.offer?.appleSigned
        summary.intermediaryPath = entry.offer?.path
        summary.intermediaryIdentity = entry.offer?.identity
        summary.hasUnendorsedIntermediary = entry.launchers.isEmpty && r.evidence.launcherInheritanceBlocked != nil && !r.evidence.exceedsIntermediaryLimit
        return summary
    }
    var quitInterruptions: [String] {
        let requests = pending.values.map { entry in
            let origin = entry.script.scoped ? " · Blessed Script" : ""
            return tool.title + " approval · " + Self.operationTitle(entry.request) + origin
        }
        return requests + (windows.activeGrants() + reviewWindows.activeGrants() + authGrants()).summaries().map { "Approval window · " + $0.name }
    }

    func enqueue(_ entry: Pending, notify: () -> Void) {
        pending[entry.request.id] = entry
        order.append(entry.request.id)
        notify()
        refreshCards()
    }

    private func takePending(_ id: UUID, preserveConfiguration: Bool = false) -> Pending? {
        guard let entry = pending.removeValue(forKey: id) else { return nil }
        order.removeAll { $0 == id }
        if !preserveConfiguration || cards[id]?.isConfiguring != true { closeCard(id) }
        return entry
    }

    private func closeCard(_ id: UUID) {
        editors.removeValue(forKey: id)?.dismiss()
        cards.removeValue(forKey: id)?.close()
    }

    private func rememberRead(_ read: ProcessDecisions.Read?, generation: UUID) {
        guard rememberApprovals, generation == windowGeneration, let read else { return }
        processDecisions.approve(read)
        if order.contains(where: { pending[$0]?.reviewRead == read }) {
            recheckingReads.append(read)
            Task { await approveWaitingReads(read) }
        }
    }

    // Concurrent XPC clients can enqueue an identical read before the user decides.
    // Re-verify each connection independently, including after every suspension.
    private func approveWaitingReads(_ read: ProcessDecisions.Read) async {
        defer {
            recheckingReads.removeAll { $0 == read }
            refreshCards()
        }
        for id in order {
            guard let waiting = pending[id], waiting.reviewRead == read,
                  processDecisions.allows(read) else { continue }
            let verification: ExecutionVerification
            do { verification = try await verifyDecision(waiting) }
            catch {
                if order.contains(id) {
                    cancel(id, outcome: failureOutcome(error, cancellation: waiting.cancellation),
                           message: error.localizedDescription, callerCanceled: callerCanceled(waiting, error: error))
                }
                continue
            }
            guard order.contains(id), processDecisions.allows(read),
                  let entry = takePending(id) else { continue }
            do {
                let result = try fulfill(entry, verification: verification)
                counts.record(.automaticApproval)
                record(.allowed, entry: entry, message: "Reused approval for this command.")
                entry.finish(.success(result), false)
            } catch {
                if callerCanceled(entry, error: error) { counts.record(.canceled) }
                record(failureOutcome(error, cancellation: entry.cancellation), entry: entry, message: error.localizedDescription)
                entry.finish(.failure(error), false)
            }
        }
    }

    private func approveWaitingWindowRequests(in scope: ApprovalWindowScope) async {
        for id in order {
            guard let waiting = pending[id], let requested = waiting.windowScope,
                  scope.covers(requested), windows.allows(scope) else { continue }
            let verification: ExecutionVerification?
            do { verification = try await verifyDecision(waiting) }
            catch {
                if order.contains(id), pending[id]?.windowScope == requested, windows.allows(scope) {
                    cancel(id, outcome: failureOutcome(error, cancellation: waiting.cancellation), message: error.localizedDescription, callerCanceled: callerCanceled(waiting, error: error))
                }
                continue
            }
            // The user may have decided the request or closed the window during verification.
            guard order.contains(id), let window = windows.matching(scope), pending[id]?.windowScope == requested, let entry = takePending(id) else { continue }
            do {
                let result = try fulfill(entry, verification: verification)
                windows.renew(window)
                publishWindows()
                counts.record(.automaticApproval)
                record(.allowed, entry: entry, message: "Allowed by a temporary approval.")
                entry.finish(.success(result), false)
            } catch {
                if callerCanceled(entry, error: error) { counts.record(.canceled) }
                record(failureOutcome(error, cancellation: entry.cancellation), entry: entry, message: error.localizedDescription)
                entry.finish(.failure(error), false)
            }
        }
        refreshCards()
    }

    func changeSigningKey(id: UUID, slot: Int, revision: (String) throws -> UUID?) throws {
        guard tool == .gpg, let position = order.firstIndex(of: id), var entry = pending[id], entry.signingReview != nil else {
            throw AuthorizationFailure("Signing request is no longer pending.")
        }
        do {
            try entry.cancellation.validate()
            try entry.validateContext()
            try entry.selectSigningKey(slot, revision: revision)
        } catch {
            cancel(id, message: error.localizedDescription)
            throw error
        }
        // Retire the old decision ID and biometric context before presenting the new choice.
        pending[id] = nil
        closeCard(id)
        order[position] = entry.request.id
        pending[entry.request.id] = entry
        refreshCards()
    }

    func decide(id: UUID, action: String, configuration: Data?) async throws {
        if let slot = GPGKeyChoice.selection(action) {
            try changeSigningKey(id: id, slot: slot, revision: credentialRevision)
            return
        }
        guard tool != .gpg || ["allow", "allowOnce", "allowTimed", "allowIntermediary", "deny"].contains(action) else { throw AuthorizationFailure("Choose an available signing approval action.") }
        guard reviewOrder.contains(id), let position = order.firstIndex(of: id), let entry = pending[id] else {
            throw AuthorizationFailure("Request is no longer pending.")
        }
        if action == "allowAuthentication" && !entry.isAuthentication {
            throw AuthorizationFailure("No account operation is pending.")
        }
        if entry.isAuthentication, !["allowAuthentication", "allowIntermediary", "deny"].contains(action) {
            throw AuthorizationFailure("Review the account operation.")
        }
        if entry.request.evidence.exceedsIntermediaryLimit, !["allowOnce", "allow", "deny"].contains(action) {
            throw AuthorizationFailure("Multiple intermediaries require a one-time decision.")
        }
        if action == "allowIntermediary" {
            guard let offer = entry.offer,
                  let alert = ApprovalCard.trustConfirmation(summary(entry), launcher: offer.launcher) else {
                throw AuthorizationFailure("No verified intermediary is available.")
            }
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard order.indices.contains(position), order[position] == id, pending[id]?.offer == offer else {
                throw AuthorizationFailure("The request changed during review.")
            }
        }
        // Claim the decision, but keep the request reachable by disconnect and exit handlers
        // until all asynchronous checks finish.
        order.remove(at: position)
        defer { refreshCards() }
        let reviewedGeneration = windowGeneration
        let verification: ExecutionVerification?
        do {
            try entry.cancellation.validate()
            try entry.request.evidence.target.validate()
            switch action {
            case "deny": verification = nil
            case "denyTwoMinutes": verification = try await verifyDecision(entry)
            case "allow", "allowOnce", "allowTimed", "allowIntermediary", "allowAuthentication", "configureAndAllow":
                let title = switch action {
                case "allowAuthentication": summary(entry).primaryAllowTitle
                case "allowTimed": windows.duration.allowTitle
                case "allowIntermediary": entry.isAuthentication ? summary(entry).primaryAllowTitle + " & Save Trust" : "Approve Once & Save Trust"
                case "configureAndAllow": "Configure and allow"
                default: entry.disclosesGitHubToken ? "Disclose Once" : "Allow Once"
                }
                try await authenticate(in: cards[id]?.touchID, action: title)
                closeCard(id)
                try entry.cancellation.validate()
                verification = try await verifyDecision(entry)
            default: throw AuthorizationFailure("Unsupported approval action.")
            }
        } catch {
            if takePending(id) != nil { failDecision(entry, error: error) }
            throw error
        }
        guard takePending(id) != nil else { throw AuthorizationFailure("Request is no longer pending.") }
        var failure: GateEvent.Outcome?
        do {
            if action == "deny" {
                failure = .denied
                let message = "You denied this request. Run the command again to request approval."
                if let client = entry.processScope?.client {
                    githubFlows[client] = nil
                    sessionFlows[client] = nil
                    processDecisions.deny(client)
                    for (other, sibling) in pending where sibling.processScope?.client == client {
                        cancel(other, outcome: .denied, message: message)
                    }
                }
                throw AuthorizationFailure(message)
            }
            if action == "denyTwoMinutes" {
                try validate(entry, verification: verification)
                guard entry.denialOffered, let launcher = entry.launchers.first else { throw AuthorizationFailure("Timed denial is unavailable.") }
                denials[entry.gate, default: LauncherDenials()].deny(launcher: launcher.requirement, name: launcher.name, classification: entry.request.classification)
                expire()
                failure = .denied
                throw AuthorizationFailure("You denied requests at this level and above for two minutes. Retry after the denial expires, or choose End under \(tool.title) → Execution Control in IrnBru.")
            }
            if let flow = entry.sessionFlow {
                guard reviewedGeneration == windowGeneration, rememberApprovals else {
                    throw AuthorizationFailure("Authentication preferences changed during approval.")
                }
                try finishSessionStep(entry, flow: flow, verification: verification, human: true,
                                      trust: action == "allowIntermediary")
                return
            }
            if let flow = entry.githubFlow {
                guard reviewedGeneration == windowGeneration, rememberApprovals, try currentAuthFlow(flow),
                      let next = flow.next(entry.request.operation, key: entry.request.key, proposed: entry.request.proposedValue) else {
                    throw AuthorizationFailure("GitHub credentials or permissions changed during approval.")
                }
                try finishAuthStep(entry, flow: flow, next: next, verification: verification,
                                   human: true, trust: action == "allowIntermediary")
                return
            }
            let replacement: GateConfiguration?
            if action == "configureAndAllow" {
                guard let configuration, configuration.count <= 128 * 1024 else { throw AuthorizationFailure("Invalid reviewed policy.") }
                let edit = try JSONDecoder().decode(GateEdit.self, from: configuration)
                replacement = try edit.applying(to: gatePolicy(entry.gate, in: entry.request.evidence.settings), for: entry.request.evidence)
            } else { replacement = nil }
            if action == "allowTimed" {
                guard rememberApprovals, reviewedGeneration == windowGeneration, entry.windowScope != nil else {
                    throw AuthorizationFailure("The timed approval is no longer available.")
                }
            }
            let result = try fulfill(entry, replacement: replacement, verification: verification)
            if action == "allowIntermediary", let offer = entry.offer {
                let settings = entry.request.evidence.settings
                let read = entry.processScope?.read
                let original = CredentialRenewal.eligible(entry.request) ? result.map { SHA256.hash(data: Data($0.utf8)) } : nil
                let save = { [weak self] in
                    let saved = try offer.save(in: settings)
                    let trusted = read?.afterTrust(saved)
                    self?.rememberRead(trusted, generation: reviewedGeneration)
                    if let original, let trusted {
                        self?.processDecisions.released(trusted, original: original)
                    }
                }
                // AWS and signers defer enrollment until final release succeeds.
                if let enrollment = entry.enrollment { enrollment.save = save }
                else { try save() }
            } else if action == "allowOnce" || action == "allow" {
                rememberRead(entry.processScope?.read, generation: reviewedGeneration)
            }
            var openedWindow = false
            if action == "allowTimed", var scope = entry.windowScope, entry.request.operation == .use || refreshRevision(&scope) {
                let profile = windowProfile(entry)
                let launcher = "\(scope.launcher.name) (PID \(scope.launcher.execution.pid))"
                let access = windowAccess(entry.request)
                var parts = [launcher, tool.title, profile, access]
                if tool == .ssh, scope.gitSSH == nil { parts.append("Any host") }
                openedWindow = windows.open(scope, title: parts.joined(separator: " · "), id: entry.request.id)
                publishWindows()
                if openedWindow, tool == .ssh || tool == .gpg || entry.githubUseWindow != nil {
                    Task { await approveWaitingWindowRequests(in: scope) }
                }
            }
            counts.record(.manualApproval)
            let message: String
            if action == "allowIntermediary", let route = entry.offer {
                message = "Approved once and requested permanent permission for " + route.path + " under " + route.launcher.name + "."
            } else {
                message = openedWindow ? "Approved by user for \(windows.duration.label)." : "Approved by user."
            }
            record(.allowed, entry: entry, message: message)
            entry.finish(.success(result), true)
        } catch {
            failDecision(entry, error: error, outcome: failure)
            throw error
        }
    }

    private func failDecision(_ entry: Pending, error: Error, outcome: GateEvent.Outcome? = nil) {
        let disconnected = outcome == nil && callerCanceled(entry, error: error)
        if disconnected { counts.record(.canceled) }
        record(outcome ?? (disconnected ? .cancelled : failureOutcome(error, cancellation: entry.cancellation)),
            entry: entry, message: error.localizedDescription)
        entry.finish(.failure(error), !disconnected)
    }

    private func refreshRevision(_ scope: inout ApprovalWindowScope) -> Bool {
        do { scope.credentialRevision = try credentialRevision(scope.credential); return true }
        catch { return false }
    }

    func authenticate(in prompt: ApprovalTouchID? = nil, action: String = "Approve request",
                      reason: String = "Approve this IrnBru request") async throws {
        if prompt?.consumeConfirmation(for: action) == true { return }
        if let machineAuthentication { try await machineAuthentication(prompt, action); return }
        if policy.requireTouchID {
            let context = LAContext()
            var failure: NSError?
            if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &failure) {
                try prompt?.begin(context, action: action)
                guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason) else { throw AuthorizationFailure("Authentication failed.") }
            } else if context.biometryType != .none || failure?.code != LAError.biometryNotAvailable.rawValue {
                throw AuthorizationFailure("Biometric authentication could not be completed.")
            }
        }
    }
    private func verifyDecision(_ entry: Pending) async throws -> ExecutionVerification {
        let evidence = entry.request.evidence
        let seals = entry.script.seals
        async let request = evidence.verify(seals: seals)
        let controllers = try await entry.script.verifyControllers()
        return try await ExecutionVerification(request: request, controllers: controllers)
    }

    private func validate(_ entry: Pending, verification: ExecutionVerification?) throws {
        guard !stopped else { throw AuthorizationFailure("Approval service stopped.") }
        try entry.cancellation.validate()
        try entry.validateContext()
        guard let verification else { throw AuthorizationFailure("Missing execution verification.") }
        try entry.script.validate(using: verification.controllers)
        if let denial = denials[entry.gate]?.matching(launchers: entry.denialLaunchers, classification: entry.request.classification) {
            throw AuthorizationFailure(denial.message(for: tool))
        }
        try verification.request.validateCurrent(entry.request.evidence)
        guard authenticationRevision == entry.machineRevision, policy(for: entry.gate).revision == entry.policyRevision,
              try (tool != .gh || requestGate(key: entry.request.key, chain: nil) == entry.gate),
              resolvedLaunchers(entry.request.evidence, gate: entry.gate) == entry.launchers,
              try agentTaskContext(for: entry.request.evidence.target) == entry.task else {
            throw AuthorizationFailure("Authorization context changed.")
        }
    }
    func setApprovalPreferences(_ defaults: KeychainDefaults) {
        let changedPreset = gatePreset != defaults.gatePreset
        guard changedPreset || rememberApprovals != defaults.rememberApprovals || windows.duration != defaults.approvalDuration else { return }
        if changedPreset {
            gatePreset = defaults.gatePreset
            packagePolicyRevision = UUID()
            initialPolicies.removeAll()
            if !tool.hasCredentialGates, !hasStoredPolicy, policy.defaultAccess != gatePreset.defaultAccess(for: tool) {
                policy = GateConfiguration(defaultAccess: gatePreset.defaultAccess(for: tool))
            }
        }
        rememberApprovals = defaults.rememberApprovals
        closeApprovalWindows(duration: defaults.approvalDuration)
        // A pending request can still be approved once, never for a newly selected interval.
        for id in order where cards[id]?.isConfiguring == false { closeCard(id) }
        refreshCards()
    }

    func closeApprovalWindows(duration: ApprovalDuration? = nil) {
        processDecisions = ProcessDecisions()
        githubFlows.removeAll()
        sessionFlows.removeAll()
        windowGeneration = UUID()
        windows = ApprovalWindows(duration: duration ?? windows.duration)
        reviewWindows = ApprovalWindows(duration: windows.duration)
        for id in pending.keys { pending[id]?.windowScope = nil }
        grantsChanged([])
    }

    private func finishSessionStep(_ entry: Pending, flow: SessionAuthFlow, verification: ExecutionVerification?,
                                   human: Bool, trust: Bool = false) throws {
        var flow = flow
        let result = try fulfill(entry, verification: verification)
        if trust, let offer = entry.offer {
            let saved = try offer.save(in: flow.binding.evidence.settings)
            guard let updated = flow.binding.evidence.expectedAfterTrust(saved) else {
                throw AuthorizationFailure("The launcher changed during authentication.")
            }
            flow.binding.evidence = updated
        }
        if human { flow.deadline = .now + .seconds(300) }
        if flow.advance(entry.request) { sessionFlows[flow.binding.evidence.target] = flow }
        publishWindows()
        counts.record(human ? .manualApproval : .automaticApproval)
        record(.allowed, entry: entry, message: (human ? "Approved " : "Reused approval for ") + flow.action.button + ".")
        entry.finish(.success(result), human)
    }

    private func makeAuthFlow(_ plan: GitHubAuthFlow.Plan, entry: Pending) throws -> GitHubAuthFlow {
        var policies: [String: UUID] = [:]
        var revisions: [String: UUID?] = [:]
        for key in plan.keys {
            revisions.updateValue(try credentialRevision(key), forKey: key)
            let gate = try tool.credentialGate(key: key)
            policies[gate] = policy(for: gate).revision
        }
        policies[entry.gate] = entry.policyRevision
        return GitHubAuthFlow(id: entry.request.id, plan: plan, evidence: entry.request.evidence, task: entry.task,
                              machine: entry.machineRevision, policies: policies, revisions: revisions)
    }

    private func currentAuthFlow(_ flow: GitHubAuthFlow) throws -> Bool {
        for (id, revision) in flow.policies where policy(for: id).revision != revision { return false }
        for (key, revision) in flow.revisions where try credentialRevision(key) != revision { return false }
        return true
    }

    private func finishAuthStep(_ entry: Pending, flow: GitHubAuthFlow, next: GitHubAuthFlow.Phase,
                                verification: ExecutionVerification?, human: Bool, trust: Bool = false) throws {
        var flow = flow
        let request = entry.request
        let written = request.proposedValue.map { CredentialValue(value: $0) }
        let value = try fulfill(entry, verification: verification, written: written)
        if trust, let offer = entry.offer {
            let saved = try offer.save(in: flow.evidence.settings)
            guard let updated = flow.evidence.expectedAfterTrust(saved) else {
                throw AuthorizationFailure("The launcher changed while approving GitHub authentication.")
            }
            flow.evidence = updated
        }
        flow.advance(to: next, key: request.key, value: value,
                     revision: request.operation == .use ? request.credentialRevision : written?.revision)
        if human { flow.deadline = .now + .seconds(300) }
        if flow.phase != .complete { githubFlows[flow.evidence.target] = flow }
        publishWindows()
        counts.record(human ? .manualApproval : .automaticApproval)
        record(.allowed, entry: entry, message: (human ? "Approved " : "Reused approval for ") + "gh auth " + flow.plan.command.rawValue + ".")
        entry.finish(.success(value), human)
    }

    private func fulfill(_ entry: Pending, replacement: GateConfiguration? = nil, verification: ExecutionVerification?,
                         written: CredentialValue? = nil) throws -> String? {
        // Freeze the default on first authorized use, never just by opening Settings.
        var save = replacement
        if save == nil, entry.request.operation != .delete, ![.keyring, .ssh, .gpg].contains(tool) {
            if tool.hasCredentialGates { save = initialPolicies[entry.gate] }
            else if !hasStoredPolicy { save = policy }
        }
        let result: String? = try AuthorizationTransaction.fulfill(request: entry.request, cancellation: entry.cancellation,
            expectedPolicyRevision: entry.policyRevision, currentPolicyRevision: { self.policy(for: entry.gate).revision },
            currentCredentialRevision: { try self.credentialRevision(entry.request.key) },
            validateExecution: { try self.validate(entry, verification: verification) },
            persistReviewedPolicy: save.map { replacement in {
                try self.persist(replacement, for: entry.gate)
            } }, perform: {
                if let perform = entry.performOAuth { return try perform() }
                switch entry.request.operation {
                case .use: return try self.load(entry.request.key)?.value
                case .save:
                    guard let proposed = entry.request.proposedValue else { throw AuthorizationFailure("Missing credential value.") }
                    try self.credentials.write(JSONEncoder().encode(written ?? CredentialValue(value: proposed)), account: entry.request.key)
                    return nil
                case .delete: try self.credentials.delete(entry.request.key); return nil
                }
            })
        if let result, !entry.isAuthentication, let read = entry.processScope?.read,
           !read.evidence.exceedsIntermediaryLimit, CredentialRenewal.eligible(entry.request),
           read.credential != nil || read.sessionDigest != nil {
            processDecisions.released(read, original: read.sessionDigest ?? SHA256.hash(data: Data(result.utf8)))
        }
        if entry.request.operation != .use {
            processDecisions.invalidate(entry.gate)
            sessionFlows = sessionFlows.filter { $0.value.binding.gate != entry.gate }
            if tool == .gh {
                githubInventory = nil
                githubFlows = githubFlows.filter { !$0.value.plan.keys.contains(entry.request.key) }
                windows.end(gate: entry.gate)
                publishWindows()
            }
            // OAuth sessions reuse a key without a revision. Retire grants after the
            // write succeeds, using the same account or shared scope as authorization.
            // Keyring has its own revisions. Legacy Fly app removals don't change the login.
            if tool.oauthService != nil, tool != .keyring,
               tool != .fly || entry.request.key == "FLY_ACCESS_TOKEN" {
                if tool.hasCredentialGates {
                    windows.end(gate: entry.gate)
                    publishWindows()
                } else {
                    closeApprovalWindows()
                }
            }
        }
        if tool != .gpg, tool != .ssh, entry.request.operation == .use {
            let evidence = entry.request.evidence
            let candidates = launcherCandidates(evidence)
            provenance.remember(evidence, launchers: candidates)
        }
        return result
    }
    func validateAWSRelease(evidence: ExecutionEvidence, verification: ExecutionEvidence.Verification, chain: AWSProfileChain) throws {
        guard !stopped, denials[tool.gateID(profile: chain.selected.name)]?.denies(launchers: provenance.resolve(evidence), classification: AWSInvocation.classification(evidence.arguments, chain: chain)) != true else { throw AuthorizationFailure("AWS authority was revoked during issuance.") }
        try verification.validateCurrent(evidence)
    }
    func validateSSHRelease(evidence: ExecutionEvidence, validation: ExecutionEvidence.Verification, revision: UUID, credentialRevision: UUID?) throws {
        guard tool == .ssh, !stopped, policy.revision == revision, let credentialKey,
              try self.credentialRevision(credentialKey) == credentialRevision,
              denials[gateID]?.denies(launchers: evidence.launchers, classification: .mutating) != true else {
            throw AuthorizationFailure("SSH authorization changed during signing.")
        }
        try validation.validateCurrent(evidence)
    }
    func validateGPGRelease(evidence: ExecutionEvidence, verification: ExecutionEvidence.Verification, revision: UUID, key: String, credentialRevision: UUID?) throws {
        guard tool == .gpg, !stopped, policy.revision == revision,
              try self.credentialRevision(key) == credentialRevision,
              denials[gateID]?.denies(launchers: provenance.resolve(evidence), classification: .localWrite) != true else {
            throw AuthorizationFailure("GPG authorization changed during signing.")
        }
        try verification.validateCurrent(evidence)
    }
    private func persist(_ replacement: GateConfiguration, for id: String? = nil) throws {
        if let id, tool.hasCredentialGates {
            guard tool.ownsCredentialGate(id) else { throw AuthorizationFailure("Choose a credential.") }
            var next = credentialPolicies
            next[id] = replacement
            try policyStore.write(JSONEncoder().encode(next), account: credentialAccount)
            credentialPolicies = next
            let initial = initialPolicies.removeValue(forKey: id)
            if initial == replacement { return }
            windows.end(gate: id)
            publishWindows()
            return
        }
        if tool == .ssh {
            try replacement.validateSSH()
        }
        try policyStore.write(JSONEncoder().encode(replacement), account: policyAccount)
        hasStoredPolicy = true
        guard policy != replacement else { return }
        policy = replacement
        for editor in editors.values { editor.dismiss() }; editors.removeAll()
        closeApprovalWindows()
    }
    func editGate(_ data: Data, for gateID: String, removeReference: ((String, UUID?, () throws -> Void) throws -> Void)? = nil) async throws {
        if let startupError { throw startupError }
        guard data.count <= 128 * 1024, !stopped else { throw AuthorizationFailure("Invalid gate edit.") }
        let decoder = JSONDecoder()
        let edits = try (try? decoder.decode([GateEdit].self, from: data)) ?? [decoder.decode(GateEdit.self, from: data)]
        let before = try LauncherSettings.load()
        let policy = policy(for: gateID)
        let replacement = try edits.applying(to: gatePolicy(gateID, in: before))
        let revision = policy.revision
        let authentication = authenticationRevision
        try await authenticate()
        guard !stopped, authentication == authenticationRevision, self.policy(for: gateID).revision == revision else { throw AuthorizationFailure("The gate changed before saving.") }
        let settings = try LauncherSettings.load()
        guard settings.revision == before.revision else { throw AuthorizationFailure("Launcher settings changed before saving.") }
        for id in edits.compactMap(\.launcher) {
            guard settings.launchers[id]?.toolReferences.contains(gateID) == true || launcherNames[id] != nil || policy.launchers[id] != nil else {
                throw AuthorizationFailure("Unknown Launcher.")
            }
        }
        let edit = edits[0]
        if edit.remove == true, let id = edit.launcher {
            guard let removeReference else { throw AuthorizationFailure("Use the tool’s gate settings to remove a launcher.") }
            guard settings.launchers[id]?.toolReferences.contains(gateID) == true || policy.launchers[id] != nil else { throw AuthorizationFailure("The launcher is no longer referenced by this gate.") }
            try removeReference(id, edit.launcherSettingsRevision) { try self.persist(replacement, for: gateID) }
            if !policies(in: settings).contains(where: { $0.key != gateID && $0.value.launchers[id] != nil }) {
                launcherNames.removeValue(forKey: id)
                launcherPaths.removeValue(forKey: id)
            }
        } else { try persist(replacement, for: gateID) }
    }
    func setTouchID(_ enabled: Bool, revision: UUID, reason: String? = nil, beforeSave: @MainActor () throws -> Void = {}) async throws {
        if let startupError { throw startupError }
        guard policy.revision == revision else { throw AuthorizationFailure("Settings changed.") }
        // Authenticate under the old policy before disabling it, and prove biometric
        // availability before enabling a preference that claims to require it.
        if enabled {
            let context = LAContext()
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
                  try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason ?? "Require Touch ID for IrnBru approvals") else { throw AuthorizationFailure("Biometric authentication is unavailable.") }
        } else { try await authenticate(reason: reason ?? "Turn off Touch ID for IrnBru approvals") }
        guard !stopped, policy.revision == revision else { throw AuthorizationFailure("Settings changed during authentication.") }
        try beforeSave()
        try persist(GateConfiguration(defaultAccess: policy.defaultAccess, defaultDenial: policy.defaultDenial,
            launchers: policy.launchers, requireTouchID: enabled, legacyLauncherKeys: policy.legacyLauncherKeys ?? []))
    }
    func controlTemporary(_ id: UUID, action: String) throws {
        guard !stopped else { throw AuthorizationFailure("Service stopped.") }
        guard action == "end" else { throw AuthorizationFailure("Unknown temporary access action.") }
        processDecisions.endRenewals()
        githubFlows = githubFlows.filter { $0.value.id != id }
        sessionFlows = sessionFlows.filter { $0.value.id != id }
        reviewWindows.end(id)
        windows.end(id)
        for gate in denials.keys { denials[gate]?.cancel(id) }
        publishWindows()
    }
    func disconnected(_ connection: RequestCancellation) {
        connection.cancel()
        for (id, entry) in pending where entry.cancellation === connection {
            cancel(id, message: "Requester disconnected.", callerCanceled: true)
        }
    }
    func cancelAll() {
        stopped = true
        closeApprovalWindows()
        for id in Array(pending.keys) { cancel(id, message: "Approval service stopped.") }
        for id in Array(cards.keys) { closeCard(id) }
        timer?.invalidate()
    }
    private func cancel(_ id: UUID, outcome: GateEvent.Outcome = .cancelled, message: String, callerCanceled: Bool = false) {
        guard let entry = takePending(id, preserveConfiguration: outcome == .cancelled && !stopped) else { return }
        if callerCanceled { counts.record(.canceled) }
        record(outcome, entry: entry, message: message)
        entry.finish(.failure(callerCanceled ? RequesterDisconnected() : AuthorizationFailure(message)), false)
        refreshCards()
    }
    private func callerCanceled(_ entry: Pending, error: Error) -> Bool {
        error is RequesterDisconnected || (try? entry.cancellation.validate()) == nil ||
            (try? entry.request.evidence.target.validate()) == nil
    }

    private func expire() {
        processDecisions.prune()
        for (id, card) in cards where pending[id] == nil && !card.isConfiguring { closeCard(id) }
        refreshCards()
        publishWindows()
        for (id, entry) in pending {
            do {
                try entry.cancellation.validate()
                try entry.validateContext()
                try entry.script.validatePending()
                let evidence = entry.request.evidence
                if tool == .ssh { try evidence.validateProcess() }
                else { try evidence.target.validate() }
            }
            catch {
                cancel(id, message: "Requester exited or changed.", callerCanceled: callerCanceled(entry, error: error))
                continue
            }
            if let denial = denials[entry.gate]?.matching(launchers: entry.launchers, classification: entry.request.classification) {
                cancel(id, outcome: .denied, message: denial.message(for: tool))
            }
        }
    }
    private func load(_ key: String) throws -> CredentialValue? {
        guard let data = try credentials.read(key) else { return nil }
        guard data.count <= ((tool == .ssh || tool == .gpg) ? 2 * 1024 * 1024 : 128 * 1024) else { throw AuthorizationFailure("Oversized stored credential.") }
        return try JSONDecoder().decode(CredentialValue.self, from: data)
    }
    private func configure(_ id: UUID, evidence: ExecutionEvidence) {
        guard let card = cards[id], !card.touchID.isActive, card.attachedSheet == nil else { return }
        let parents = evidence.configurableParents
        guard !parents.isEmpty, let editableTool = GatePolicyTool(rawValue: tool.rawValue) else { return }
        guard let entry = pending[id] else { return }
        let editor = GateEditor(policy: gatePolicy(entry.gate, in: evidence.settings), tool: editableTool, parents: parents, hint: entry.request.gatePolicyHint) { [weak self] edit in
                guard let data = try? JSONEncoder().encode(edit) else { return }
                Task { @MainActor in try? await self?.decide(id: id, action: "configureAndAllow", configuration: data) }
            }
        editors[id] = editor
        card.beginSheet(editor.window)
    }
    private func refreshCards() {
        for id in reviewOrder where cards[id] == nil {
            guard let slot = ApprovalCard.availableSlot, let entry = pending[id] else { break }
            let evidence = entry.request.evidence
            let request = summary(entry)
            let card = ApprovalCard(summary: request, evidence: evidence, slot: slot, launcher: entry.launchers.first,
                                    gitSSH: entry.request.gitSSH, requiresTouchID: requiresTouchID,
                                    details: { [weak self] in self?.openDetails(id) }, decide: { [weak self] action in
                if action == "configure" { self?.configure(id, evidence: evidence) }
                else if let self, let slot = GPGKeyChoice.selection(action) {
                    // Retire the old approval before the next click or scan can be delivered.
                    try? self.changeSigningKey(id: id, slot: slot, revision: self.credentialRevision)
                } else { Task { @MainActor in try? await self?.decide(id: id, action: action, configuration: nil) } }
            })
            cards[id] = card
            card.present()
            card.listenForTouchID(using: self, action: request.opensWindowByDefault ? request.approvalDuration.allowTitle : request.primaryAllowTitle)
        }
    }
}

@MainActor class ApprovalCard: NSPanel {
    private static let occupied = NSMapTable<NSNumber, ApprovalCard>.strongToWeakObjects()
    static var availableSlot: Int? { (0..<3).first { occupied.object(forKey: NSNumber(value: $0)) == nil } }
    let slot: Int
    private(set) var touchID: ApprovalTouchID!
    private var closed = false
    private(set) var processHover: ProcessChainHover?
    private var trackingMoreMenu = false
    var isConfiguring: Bool { trackingMoreMenu || attachedSheet != nil }

    @objc private func moreMenuOpened(_ notification: Notification) { trackingMoreMenu = true }
    @objc private func moreMenuClosed(_ notification: Notification) { trackingMoreMenu = false }

    var configure: ((ApprovalCard) -> Void)?
    override func close() {
        guard !closed else { return }
        closed = true
        processHover?.dismiss()
        Self.occupied.removeObject(forKey: NSNumber(value: slot))
        if let sheet = attachedSheet { endSheet(sheet, returnCode: .cancel) }
        super.close()
        touchID.end()
    }
    private let evidence: ExecutionEvidence
    private let primaryButton: NSButton
    private var timedButton: NSButton?
    private var keyboardDecisionsEnabled = false

    private var shortcut = ApprovalShortcut.none

    private let launcherKey: String?

    static func matchesAssociation(frontmost: ProcessExecution, evidence: ExecutionEvidence,
                                   launcherKey: String? = nil, associations: [FocusAssociation],
                                   identity: (ProcessExecution) -> String? = { $0.focusIdentity() }) -> Bool {
        guard !associations.isEmpty, let app = identity(frontmost) else { return false }
        var helpers = Set<String>()
        for pair in associations where pair.appKey == app {
            switch pair.source {
            case .verifiedLauncher(let key):
                if key == launcherKey { return true }
            case .bundledHelper(let key):
                helpers.insert(key)
            }
        }
        guard !helpers.isEmpty else { return false }
        return ([evidence.target] + evidence.ancestors).contains { process in
            identity(process).map(helpers.contains) == true
        }
    }

    private func matchesRequester(_ pid: pid_t?) -> Bool {
        guard let pid, let frontmost = try? ProcessExecution.capture(pid) else { return false }
        return evidence.target == frontmost || evidence.ancestors.contains(frontmost)
            || Self.matchesAssociation(frontmost: frontmost, evidence: evidence, launcherKey: launcherKey,
                                       associations: AppPreferences.focusAssociations)
    }

    func present(frontmostPID: pid_t? = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                 focus: ApprovalWindowFocus = AppPreferences.approvalWindowFocus,
                 shortcut: ApprovalShortcut = AppPreferences.approvalShortcut) {
        self.shortcut = shortcut
        keyboardDecisionsEnabled = switch focus {
        case .never: false
        case .activeApp: ApprovalPresentation.shared.keyWindow == nil && matchesRequester(frontmostPID)
        case .always: true
        }
        if keyboardDecisionsEnabled && shortcut == .enter { defaultButtonCell = primaryButton.cell as? NSButtonCell }
        ApprovalPresentation.shared.show(self, takingFocus: keyboardDecisionsEnabled)
        ApprovalChime.play(takesFocus: keyboardDecisionsEnabled)
    }
    func listenForTouchID(using approvals: ToolApprovals, action: String) {
        guard primaryButton.action != #selector(allowIntermediary) else { return }
        touchID.listen(approvals.makeTouchIDContext, beside: primaryButton, action: action,
                       required: approvals.requiresTouchID, timedButton: timedButton)
    }

    override func sendEvent(_ event: NSEvent) {
        if !touchID.isActive, keyboardDecisionsEnabled, isKeyWindow, attachedSheet == nil, event.type == .keyDown,
           let key = event.charactersIgnoringModifiers {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            if key == "\u{1b}", modifiers.isEmpty {
                if !event.isARepeat { denyRequest() }
                return
            }
            if key == "\r" || key == "\u{3}" {
                // Consume unmatched Return events too so AppKit cannot activate a button.
                if !event.isARepeat, !primaryButton.isHidden,
                   (shortcut == .enter && modifiers.isEmpty) || (shortcut == .commandEnter && modifiers == .command) {
                    primaryButton.performClick(nil)
                }
                return
            }
        }
        super.sendEvent(event)
    }

    static func callerDetails(_ evidence: ExecutionEvidence, launcher: VerifiedLauncher?) -> String {
        let host = Host.current().localizedName ?? "This Mac"
        let identity = launcher.map { "Verified launcher: \($0.name)\n\($0.requirement)" }
            ?? evidence.launcherBehindIntermediary.map { "Verified application: \($0.name)\n\($0.requirement)\n\(evidence.launcherInheritanceBlocked ?? "")" }
            ?? (evidence.kind == .managementApp ? "Authenticated IrnBru settings" : "Unverified Launcher")
        let chain = (evidence.ancestors.reversed() + [evidence.target]).map { "\($0.pid)  \($0.path)" }.joined(separator: "\n")
        return "\(host)\n\(identity)\nWorking directory: \(evidence.workingDirectory)\n\nProcess chain (parent → child)\n\(chain)"
    }
    private var trustOffer: ApprovalSummary?
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let onDetails: () -> Void
    private let onDecide: (String) -> Void
    init(summary: ApprovalSummary, evidence: ExecutionEvidence, slot: Int, launcher verifiedLauncher: VerifiedLauncher? = nil,
         gitSSH: GitSSHOperation? = nil, requiresTouchID: Bool = false, allowTitle: String? = nil,
         canConfigure: Bool = false, showsDetails: Bool = true, isBlessing: Bool = false,
         details: @escaping () -> Void, decide: @escaping (String) -> Void) {
        self.evidence = evidence
        launcherKey = verifiedLauncher?.requirement
        primaryButton = NSButton(title: allowTitle ?? summary.primaryAllowTitle, target: nil, action: nil)
        self.slot = slot
        onDetails = details
        onDecide = decide
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 700)
        let width = min(ApprovalLayout.compactWidth, screen.width - 32)
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 180), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "IrnBru"
        ApprovalLayout.style(self)
        level = .floating
        hidesOnDeactivate = false

        let offersTrust = summary.intermediaryName != nil
        let heading = ApprovalLayout.title(summary.title)
        let innerWidth = width - 2 * ApprovalLayout.margin - 26
        heading.preferredMaxLayoutWidth = innerWidth
        func attribute(_ icon: String, _ label: String, _ value: String) -> NSStackView {
            let mark = ApprovalLayout.symbol(icon)
            mark.widthAnchor.constraint(equalToConstant: 15).isActive = true
            let key = ApprovalLayout.section(label)
            key.widthAnchor.constraint(equalToConstant: 75).isActive = true
            let field = NSTextField(wrappingLabelWithString: value)
            field.font = .monospacedSystemFont(ofSize: 11.5, weight: .medium)
            field.preferredMaxLayoutWidth = innerWidth - 104
            field.isSelectable = true
            let row = NSStackView(views: [mark, key, field])
            row.spacing = 7
            row.alignment = .firstBaseline
            return row
        }
        var overview: [NSView] = [heading]
        if !isBlessing && summary.disclosesGitHubToken == true {
            let effect = NSTextField(wrappingLabelWithString: "gh will receive the token and can read its value.")
            effect.preferredMaxLayoutWidth = innerWidth
            effect.toolTip = summary.classification
            overview.append(effect)
        } else {
            overview.append(attribute("shield.lefthalf.filled", "Access", summary.classification))
        }
        let awsCommand = evidence.kind == .aws ? AWSInvocation.diagnosticCommand(evidence.arguments) : nil
        if let awsCommand {
            overview.append(attribute("terminal", "Command", awsCommand))
        }
        if let keys = summary.signingKeys, let slot = summary.signingSlot {
            let picker = NSPopUpButton()
            picker.setAccessibilityLabel("Signing key")
            picker.cell?.lineBreakMode = .byTruncatingMiddle
            for key in keys {
                picker.addItem(withTitle: key.label)
                picker.lastItem?.tag = key.slot
                picker.lastItem?.toolTip = key.fingerprint
                picker.lastItem?.representedObject = key.action
            }
            picker.selectItem(withTag: slot)
            picker.target = self
            picker.action = #selector(selectSigningKey(_:))
            picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [ApprovalLayout.symbol("key"), ApprovalLayout.section("Signing key"), picker])
            row.alignment = .centerY
            row.spacing = 7
            overview.append(row)
        } else if let key = summary.signingKeyName {
            overview.append(attribute("key", "Signing key", key))
        } else if !summary.credential.isEmpty {
            let script = evidence.kind == .scriptRunner || evidence.kind == .blessedScriptRun || evidence.kind == .managementApp
            let label = evidence.kind == .aws ? "Profile" : (script ? "Script" : "Credential")
            if !isBlessing && summary.disclosesGitHubToken == true {
                let key = NSTextField(wrappingLabelWithString: summary.credential)
                key.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
                key.isSelectable = true
                key.preferredMaxLayoutWidth = innerWidth - 24
                key.setAccessibilityLabel("Credential")
                overview.append(NSStackView(views: [ApprovalLayout.symbol("key"), key]))
            } else {
                overview.append(attribute(script ? "terminal" : "key", label, summary.credential))
            }
        }
        let overviewStack = ApprovalLayout.stack(overview, spacing: 5)
        overviewStack.setCustomSpacing(8, after: heading)
        ApprovalLayout.fill(overview, in: overviewStack)
        let request = ApprovalLayout.card(overviewStack)

        let verified = summary.launcherRequirement != nil
        let application = verified ? verifiedLauncher : evidence.launcherBehindIntermediary
        let verification = verified || offersTrust ? "Verified launcher" : application.map { _ in "Verified application" }
        let identity = ApprovalLayout.launcher(application?.name ?? summary.launcher, verification: verification,
            iconPath: application.map { $0.bundlePath ?? $0.execution.path }, width: width - 2 * ApprovalLayout.margin - 110)

        let host = ApprovalLayout.section(Host.current().localizedName ?? "This Mac")
        host.toolTip = "Computer name"
        host.lineBreakMode = .byTruncatingMiddle
        host.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let processes = evidence.ancestors.reversed() + [evidence.target]
        let chainFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        func chainPart(_ text: String, color: NSColor = .labelColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: chainFont, .foregroundColor: color])
        }
        let chainSteps = processes.map { process -> NSAttributedString in
            let name = process.path.isEmpty ? "Executable unavailable" : URL(fileURLWithPath: process.path).lastPathComponent
            let step = NSMutableAttributedString(attributedString: chainPart(name))
            step.append(chainPart(" \(process.pid)", color: isBlessing ? .tertiaryLabelColor : .secondaryLabelColor))
            if offersTrust, process.path == summary.intermediaryPath {
                step.addAttribute(.backgroundColor, value: NSColor.systemPurple.withAlphaComponent(0.16),
                                  range: NSRange(location: 0, length: step.length))
            }
            return step
        }
        let visibleSteps: [Int?] = !offersTrust && chainSteps.count > 4
            ? [0, nil, chainSteps.count - 2, chainSteps.count - 1]
            : chainSteps.indices.map { $0 }
        let body = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.paragraphSpacing = 6
        let prose: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor,
                                                  .paragraphStyle: paragraph]
        if let reason = summary.approvalReason {
            body.append(NSAttributedString(string: reason + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: paragraph
            ]))
        }
        if awsCommand == "aws devicefarm create-upload" {
            body.append(NSAttributedString(string: "Device Farm returns a presigned URL. Anyone with the URL can upload a file until it expires.\n", attributes: prose))
        }
        // An ordinary SSH request can carry a fallback warning instead of a verified Git operation.
        let sshNotice = gitSSH == nil ? summary.gitSSHDetails : nil
        for disclosure in [sshNotice, summary.windowNotice].compactMap({ $0 }) {
            body.append(NSAttributedString(string: disclosure + "\n", attributes: prose))
        }
        if isBlessing {
            body.append(NSAttributedString(string: "Process Chain\n", attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: NSColor.secondaryLabelColor
            ]))
        }
        var entries: [ProcessChainHover.Entry] = []
        for (index, position) in visibleSteps.enumerated() {
            if index > 0 { body.append(chainPart(" → ", color: .secondaryLabelColor)) }
            let step = position.map { chainSteps[$0] } ?? chainPart("…")
            let range = NSRange(location: body.length, length: step.length)
            if let position {
                let process = processes[position]
                let arguments = process == evidence.target ? evidence.arguments : nil
                entries.append(.init(range: range) { ProcessChainHover.command(process, arguments: arguments) })
            } else {
                entries.append(.init(range: range) { chainSteps.map(\.string).joined(separator: " → ") })
            }
            body.append(step)
        }
        let scroll = ApprovalTextScrollView(frame: .zero)
        let chain = scroll.text
        chain.textContainerInset = .zero
        chain.textContainer?.lineFragmentPadding = 0
        chain.textStorage?.setAttributedString(body)
        chain.setAccessibilityLabel("Approval reason and process chain")
        processHover = ProcessChainHover(text: chain, entries: entries)
        let primaryAction = summary.authenticationAction != nil ? #selector(allowAuthentication) : summary.opensWindowByDefault ? #selector(allowTimed) : #selector(allowOnce)
        let allow = primaryButton
        allow.target = self
        allow.action = allowTitle == nil ? primaryAction : #selector(allowRequest)
        let timed = NSButton(title: summary.approvalDuration.allowTitle, target: self, action: #selector(allowTimed))
        let deny = NSButton(title: "Deny", target: self, action: #selector(denyRequest))
        let detail = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Details") ?? NSImage(),
                              target: self, action: #selector(showDetails))
        detail.setAccessibilityLabel("Details")
        detail.toolTip = "Review request details"
        detail.isHidden = !showsDetails
        ApprovalLayout.styleMore(more)
        if summary.canDenyTwoMinutes { more.addItem(withTitle: "Deny for 2 Minutes"); more.lastItem?.representedObject = "denyTwoMinutes" }
        if canConfigure || summary.configurableParents?.isEmpty == false { more.addItem(withTitle: "Configure Gate…"); more.lastItem?.representedObject = "configure" }
        if showsDetails && !isBlessing {
            more.addItem(withTitle: "Request Details…")
            more.lastItem?.representedObject = "details"
        }
        if offersTrust {
            more.addItem(withTitle: "About Intermediary Trust…")
            more.lastItem?.representedObject = "guide"
        }
        if let menu = more.menu {
            NotificationCenter.default.addObserver(self, selector: #selector(moreMenuOpened), name: NSMenu.didBeginTrackingNotification, object: menu)
            NotificationCenter.default.addObserver(self, selector: #selector(moreMenuClosed), name: NSMenu.didEndTrackingNotification, object: menu)
        }
        more.target = self; more.action = #selector(moreAction); more.isEnabled = more.numberOfItems > 1
        more.isHidden = !more.isEnabled
        identity.addArrangedSubview(NSView())
        identity.addArrangedSubview(ApprovalLayout.symbol("desktopcomputer", size: 11))
        identity.addArrangedSubview(host)
        detail.isBordered = false
        detail.contentTintColor = .secondaryLabelColor
        identity.addArrangedSubview(detail)
        let trailing = summary.offersWindowChoice ? [allow, timed] : [allow]
        let actions = ApprovalLayout.actions(leading: [deny, more], trailing: trailing)
        touchID = ApprovalTouchID(actions: actions, approvalDuration: summary.approvalDuration)
        var fullWidth: [NSView]
        if isBlessing {
            fullWidth = [request, identity, scroll]
        } else {
            let line = ApprovalLayout.divider()
            var sections: [NSView] = [line]
            if let gitSSH {
                sections.append(attribute("globe", "Destination", gitSSH.destination))
                sections.append(attribute("arrow.triangle.branch", "Repository", gitSSH.repository))
                sections.append(attribute("terminal", "Service", gitSSH.service))
            }
            sections.append(scroll)
            for section in sections {
                overviewStack.addArrangedSubview(section)
                section.widthAnchor.constraint(equalTo: overviewStack.widthAnchor).isActive = true
            }
            overviewStack.setCustomSpacing(9, after: line)
            allow.bezelColor = .controlAccentColor
            fullWidth = [identity, request]
            if let label = summary.trustLabel, let explanation = summary.trustExplanation, let signature = summary.trustIdentity {
                trustOffer = summary
                fullWidth.append(trustCard(label, explanation: explanation, signature: signature, width: innerWidth))
            }
        }
        if requiresTouchID && summary.offersWindowChoice {
            timedButton = timed
            fullWidth.append(touchID.duration)
        }
        fullWidth += [ApprovalLayout.divider(), actions]
        let stack = ApprovalLayout.stack(fullWidth, spacing: 9)
        ApprovalLayout.install(stack, in: contentView!)
        ApprovalLayout.fill(fullWidth, in: stack)
        let textHeight = ApprovalLayout.textHeight(chain, width: isBlessing ? width - 2 * ApprovalLayout.margin : innerWidth)
        scroll.heightAnchor.constraint(equalToConstant: textHeight).isActive = true
        contentView?.layoutSubtreeIfNeeded()
        let chrome = frame.height - contentRect(forFrameRect: frame).height
        let desired = ceil(stack.fittingSize.height + ApprovalLayout.verticalInsets + chrome)
        let area = Self.placement(on: screen, width: width, height: desired)
        // VoiceOver skips the heading on entry when it sits inside the scrolling body.
        if desired > area.height { setAccessibilityTitle(summary.title) }
        ApprovalLayout.fit(stack, in: self, maxHeight: area.height - chrome)
        setFrameTopLeftPoint(NSPoint(x: area.minX, y: area.maxY))
        Self.occupied.setObject(self, forKey: NSNumber(value: slot))
    }

    // Keep existing decisions stationary when another request arrives.
    private static func placement(on screen: NSRect, width: CGFloat, height: CGFloat) -> NSRect {
        let frames = occupied.objectEnumerator()?.allObjects.compactMap { ($0 as? ApprovalCard)?.frame } ?? []
        let bounds = screen.insetBy(dx: 16, dy: 4)
        var largest = NSRect.zero
        for right in stride(from: bounds.maxX, through: bounds.minX + width, by: -(width + 8)) {
            let column = NSRect(x: right - width, y: bounds.minY, width: width, height: bounds.height)
            let obstacles = frames.filter { column.intersects($0) }.sorted { $0.maxY > $1.maxY }
            let tops = [column.maxY] + obstacles.map { $0.minY - 8 }
            let bottoms = obstacles.map { $0.maxY + 8 } + [column.minY]
            for (top, bottom) in zip(tops, bottoms) where top > bottom {
                let space = NSRect(x: column.minX, y: bottom, width: width, height: top - bottom)
                if space.height >= height { return space }
                if space.height > largest.height { largest = space }
            }
        }
        return largest.height >= 180 ? largest : bounds
    }
    @objc private func moreAction() {
        if let action = more.selectedItem?.representedObject as? String {
            more.selectItem(at: 0)
            if action == "details" { showDetails() }
            else if action == "guide" { openIntermediaryGuide() }
            else if action == "configure", let configure { configure(self) }
            else { onDecide(action) }
        }
    }
    @objc private func selectSigningKey(_ sender: NSPopUpButton) {
        guard let action = sender.selectedItem?.representedObject as? String else { return }
        touchID.end()
        onDecide(action)
    }
    static func trustConfirmation(_ summary: ApprovalSummary, launcher: VerifiedLauncher) -> NSAlert? {
        guard let name = summary.intermediaryName, let warning = summary.intermediaryWarning,
              let identity = summary.trustIdentity else { return nil }
        let alert = NSAlert()
        alert.window.level = .modalPanel
        alert.alertStyle = .informational
        alert.icon = NSWorkspace.shared.icon(forFile: launcher.bundlePath ?? launcher.execution.path)
        alert.messageText = "Always Trust \(name) for \(launcher.name)?"
        alert.informativeText = warning

        func line(_ value: String) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: value)
            field.preferredMaxLayoutWidth = 302
            field.font = .systemFont(ofSize: 11)
            field.isSelectable = true
            return field
        }
        let path = line(launcher.execution.path)
        path.textColor = .secondaryLabelColor
        let fields = [line(identity), path]
        let stack = ApprovalLayout.stack(fields, spacing: 4)
        let box = ApprovalLayout.card(stack, padding: 9)
        box.widthAnchor.constraint(equalToConstant: 322).isActive = true
        box.setFrameSize(box.fittingSize)
        let revoke = line("Revoke anytime in Verified Launchers.")
        revoke.textColor = .secondaryLabelColor
        let accessory = ApprovalLayout.stack([box, revoke], spacing: 8)
        accessory.alignment = .centerX
        accessory.setFrameSize(accessory.fittingSize)
        alert.accessoryView = accessory
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Approve Once & Save Trust")
        return alert
    }

    private func trustCard(_ label: String, explanation: String, signature: String, width: CGFloat) -> NSBox {
        let checkbox = NSButton(checkboxWithTitle: label, target: self, action: #selector(changeTrust))
        if trustOffer?.defaultsToTrust == true {
            checkbox.state = .on
            changeTrust(checkbox)
        }
        checkbox.font = .boldSystemFont(ofSize: 13)
        checkbox.setAccessibilityHelp(explanation)
        checkbox.cell?.lineBreakMode = .byTruncatingMiddle
        checkbox.toolTip = label
        checkbox.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let guide = NSButton(title: "Learn More ↗", target: self, action: #selector(openIntermediaryGuide))
        guide.isBordered = false
        guide.font = .systemFont(ofSize: 12)
        guide.contentTintColor = .irnBruAccentInk
        guide.setAccessibilityLabel("Learn more about intermediary trust")
        let row = NSStackView(views: [checkbox, NSView(), guide])
        row.spacing = 4
        let risk = NSTextField(wrappingLabelWithString: explanation)
        let source = NSTextField(wrappingLabelWithString: signature)
        source.textColor = .secondaryLabelColor
        source.font = .systemFont(ofSize: 11)
        let content = ApprovalLayout.stack([row, risk, source], spacing: 5)
        row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        for field in [risk, source] {
            field.preferredMaxLayoutWidth = width - 21
            field.widthAnchor.constraint(equalTo: content.widthAnchor, constant: -21).isActive = true
        }
        content.alignment = .trailing
        let box = ApprovalLayout.card(content)
        ApprovalLayout.tintOption(box)
        return box
    }

    @objc private func changeTrust(_ sender: NSButton) {
        guard let trustOffer else { return }
        // A scan started for a one-time approval must never save a trust rule.
        touchID.cancelAuthentication()
        let trusting = sender.state == .on
        primaryButton.title = trustOffer.approvalTitle(trusting: trusting)
        primaryButton.action = trusting ? #selector(allowIntermediary) : trustOffer.authenticationAction != nil ? #selector(allowAuthentication) : #selector(allowOnce)
    }

    @objc private func allowIntermediary() { onDecide("allowIntermediary") }
    @objc private func openIntermediaryGuide() { NSWorkspace.shared.open(ApprovalSummary.intermediaryGuide) }
    @objc private func allowAuthentication() { onDecide("allowAuthentication") }
    @objc private func allowOnce() { onDecide("allowOnce") }
    @objc private func allowTimed() { onDecide("allowTimed") }
    @objc private func allowRequest() { onDecide("allow") }
    @objc private func denyRequest() { onDecide("deny") }
    @objc private func showDetails() { onDetails() }
}
