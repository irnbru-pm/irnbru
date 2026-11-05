import AppKit
import LocalAuthentication
import AV5Authorization
import AV5UI

@MainActor final class GitHubApprovals {
    private struct Pending {
        let launchers: [VerifiedLauncher]
        let task: AgentTaskContext?
        let denialOffered: Bool
        let request: CredentialRequest
        let cancellation: RequestCancellation
        let policyRevision: UUID
        let expires: ContinuousClock.Instant
        let finish: (Result<String?, Error>, Bool) -> Void
    }
    private let credentials = VaultStore()
    private let policyStore = VaultStore(service: "com.automicvault.av5.gate-policy")
    private var provenance = RetainedProvenance()
    private var denials = LauncherDenials()
    private let grants = TemporaryAccessGrantController()
    private var launcherNames: [String: String] = [:]
    private var stopped = false
    var grantsChanged: ([GrantSummary]) -> Void = { _ in }
    private var policy = GateConfiguration()
    private var startupError: Error?
    private var pending: [UUID: Pending] = [:]
    private var order: [UUID] = []
    private var editors: [UUID: GateEditor] = [:]
    private var cards: [UUID: ApprovalCard] = [:]
    private var timer: Timer?
    var isAvailable: Bool { startupError == nil }
    var openDetails: () -> Void = {}

    init() {
        do {
            if let data = try policyStore.read("gh") { policy = try JSONDecoder().decode(GateConfiguration.self, from: data) }
            try policy.validate()
        } catch { startupError = error }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.expire() }
        }
    }
    func submit(operation: CredentialOperation, key: String, evidence: ExecutionEvidence, proposed: String?, cancellation: RequestCancellation,
                notify: () -> Void, finish: @escaping (Result<String?, Error>, Bool) -> Void) throws {
        if let startupError { throw startupError }
        guard pending.count < 64 else { throw AuthorizationFailure("Approval queue is full.") }
        let value = try load(key)
        let request = try CredentialRequest(operation: operation, key: key, credentialRevision: value?.revision, evidence: evidence, proposedValue: proposed)
        try cancellation.validate()
        if operation == .use && value == nil { throw AuthorizationFailure("not found") }
        guard !stopped else { throw AuthorizationFailure("Approval service stopped.") }
        let launchers = provenance.resolve(evidence)
        for launcher in launchers { launcherNames[launcher.requirement] = launcher.name }
        let task = try agentTaskContext(for: evidence.target)
        let decision = policy.decision(for: request, launchers: launchers)
        if decision == .deny || denials.denies(launchers: launchers, classification: request.classification) {
            throw AuthorizationFailure("Denied by GitHub gate policy.")
        }
        let entry = Pending(launchers: launchers, task: task, denialOffered: false, request: request,
            cancellation: cancellation, policyRevision: policy.revision, expires: .now.advanced(by: .seconds(300)), finish: finish)
        if decision == .allow {
            finish(.success(try fulfill(entry)), false); return
        }
        if operation == .use, let launcher = launchers.first, let task,
           evidence.launchers.contains(launcher) || policy.launchers[launcher.requirement]?.allowDetachedProcesses == true {
            var result: String?
            if try grants.withActiveLease(authorizationGateID: "gh", launcherDesignatedRequirement: launcher.requirement,
                launcherRuntimeProtection: launcher.runtime, agentTaskContext: task, classification: request.classification, { _ in
                    result = try fulfill(entry); return true
                }) != nil {
                finish(.success(result), false); return
            }
        }
        let offerDenial = launchers.first.map { denials.presented($0.requirement) } ?? false
        pending[request.id] = Pending(launchers: launchers, task: task, denialOffered: offerDenial, request: request,
            cancellation: cancellation, policyRevision: policy.revision, expires: entry.expires, finish: finish)
        order.append(request.id)
        notify(); refreshCards()
    }
    func snapshot() throws -> Data {
        let summaries = order.compactMap { pending[$0].map(summary) }
        let names = try credentials.names()
        var snapshot = ApprovalSnapshot(requests: summaries, credentials: names, policy: policy, error: startupError?.localizedDescription)
        snapshot.grants = grants.snapshots().map(GrantSummary.init)
        snapshot.denials = denials.active(); snapshot.launcherNames = launcherNames
        return try JSONEncoder().encode(snapshot)
    }
    private func summary(_ entry: Pending) -> ApprovalSummary {
        let r = entry.request
        let command = redactedAuthorizationArguments(tool: "gh", arguments: r.evidence.arguments).joined(separator: " ")
        let chain = ([r.evidence.target] + r.evidence.ancestors).map { "\($0.pid): \($0.path)" }.joined(separator: "\n")
        let effect = r.operation == .use ? "Approving gives this Target control of the credential in its memory." : r.operation == .save ? "Approving stores the credential supplied by this Target in AV5's private Keychain." : "Approving removes this credential from AV5's private Keychain."
        let title = r.operation == .save ? "Save GitHub credential?" : r.operation == .delete ? "Delete GitHub credential?" : r.classification == .secretDump ? "Disclose GitHub token?" : "Allow GitHub credential use?"
        var summary = ApprovalSummary(id: r.id, title: title, credential: r.key,
            launcher: entry.launchers.first?.name ?? "Unverified Launcher",
            classification: r.operation == .use ? operationClassificationTitle(r.classification) : "Credential \(r.operation.rawValue)",
            details: "\(Host.current().localizedName ?? "This Mac")\nCredential: \(r.key)\nCommand: gh \(command)\nWorking directory: \(r.evidence.workingDirectory)\n\nLive launch chain:\n\(chain)\n\n\(effect)\(r.operation == .use && r.classification == .unknown ? " This command is unclassified and may disclose the token." : "")",
            canGrantTenMinutes: grantScope(entry) != nil, canDenyTwoMinutes: entry.denialOffered)
        summary.launcherRequirement = entry.launchers.first?.requirement
        summary.launcherRuntime = entry.launchers.first?.runtime.secretGateAdmissionRequirement
        return summary
    }
    func decide(id: UUID, action: String, configuration: Data?) async throws {
        guard let entry = pending.removeValue(forKey: id) else { throw AuthorizationFailure("Request is no longer pending.") }
        editors.removeValue(forKey: id)?.dismiss()
        order.removeAll { $0 == id }; cards.removeValue(forKey: id)?.close(); refreshCards()
        do {
            guard ["allow", "deny", "configureAndAllow", "allowTenMinutes", "denyTwoMinutes"].contains(action) else { throw AuthorizationFailure("Unsupported approval action.") }
            if action == "deny" { throw AuthorizationFailure("Denied by user.") }
            if action == "denyTwoMinutes" {
                try validate(entry)
                guard entry.denialOffered, let launcher = entry.launchers.first else { throw AuthorizationFailure("Timed denial is unavailable.") }
                denials.deny(launcher: launcher.requirement, name: launcher.name, classification: entry.request.classification)
                expire()
                throw AuthorizationFailure("Denied for two minutes.")
            }
            try await authenticate()
            try validate(entry)
            let replacement: GateConfiguration?
            if action == "configureAndAllow" {
                guard let configuration, configuration.count <= 128 * 1024, let launcher = entry.launchers.first else { throw AuthorizationFailure("Invalid reviewed policy.") }
                let edit = try JSONDecoder().decode(GateEdit.self, from: configuration)
                replacement = try edit.applying(to: policy, requiredLauncher: launcher.requirement)
            } else { replacement = nil }
            if action == "allowTenMinutes", grantScope(entry) == nil { throw AuthorizationFailure("Timed access is unavailable.") }
            let result = try fulfill(entry, replacement: replacement)
            if action == "allowTenMinutes" {
                guard let scope = grantScope(entry), let launcher = entry.launchers.first else { throw AuthorizationFailure("Timed access is unavailable.") }
                grants.startWithLease(scope: scope, launcherName: launcher.name, authorizationGateName: "GitHub CLI") { _ in () }
                grantsChanged(grants.snapshots().map(GrantSummary.init))
            }
            entry.finish(.success(result), true)
        } catch {
            entry.finish(.failure(error), true)
            throw error
        }
    }
    private func authenticate() async throws {
        if policy.requireTouchID {
            let context = LAContext()
            var failure: NSError?
            if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &failure) {
                guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Approve this Automic Vault request") else { throw AuthorizationFailure("Authentication failed.") }
            } else if context.biometryType != .none || failure?.code != LAError.biometryNotAvailable.rawValue {
                throw AuthorizationFailure("Biometric authentication could not be completed.")
            }
        }
    }
    private func validate(_ entry: Pending) throws {
        guard !stopped, ContinuousClock.now < entry.expires else { throw AuthorizationFailure("Approval expired or service stopped.") }
        try entry.cancellation.validate()
        guard !denials.denies(launchers: entry.launchers, classification: entry.request.classification) else { throw AuthorizationFailure("Denied by temporary Launcher policy.") }
        try entry.request.evidence.validate()
        guard policy.revision == entry.policyRevision,
              provenance.resolve(entry.request.evidence) == entry.launchers,
              try agentTaskContext(for: entry.request.evidence.target) == entry.task else {
            throw AuthorizationFailure("Authorization context changed.")
        }
    }
    private func grantScope(_ entry: Pending) -> TemporaryAccessGrantScope? {
        guard entry.request.operation == .use, let launcher = entry.launchers.first,
              let runtime = launcher.runtime.secretGateAdmissionRequirement, let task = entry.task,
              entry.request.evidence.launchers.contains(launcher) || policy.launchers[launcher.requirement]?.allowDetachedProcesses == true,
              temporaryAccessGrantUnavailableReason(hasToolSpecificGate: true, classification: entry.request.classification,
                  launcherRuntimeProtection: launcher.runtime, agentTaskContext: task) == nil else { return nil }
        return TemporaryAccessGrantScope(authorizationGateID: "gh", launcherDesignatedRequirement: launcher.requirement,
            launcherRuntimeRequirement: runtime, agentTaskContext: task)
    }
    private func fulfill(_ entry: Pending, replacement: GateConfiguration? = nil) throws -> String? {
        try validate(entry)
        // Script execution/registration is not an accepted AV5 protocol operation in
        // this stage. No caller-supplied Blessing or capability claim creates authority.
        let result: String? = try AuthorizationTransaction.fulfill(request: entry.request, cancellation: entry.cancellation,
            expectedPolicyRevision: entry.policyRevision, currentPolicyRevision: { self.policy.revision },
            currentCredentialRevision: { try self.load(entry.request.key)?.revision },
            validateExecution: { try self.validate(entry) },
            persistReviewedPolicy: replacement.map { replacement in {
                try self.persist(replacement)
            } }, perform: {
                switch entry.request.operation {
                case .use: return try self.load(entry.request.key)?.value
                case .save:
                    guard let proposed = entry.request.proposedValue else { throw AuthorizationFailure("Missing credential value.") }
                    try self.credentials.write(JSONEncoder().encode(CredentialValue(value: proposed)), account: entry.request.key)
                    return nil
                case .delete: try self.credentials.delete(entry.request.key); return nil
                }
            })
        if entry.request.operation == .use { provenance.remember(entry.request.evidence, launchers: entry.launchers) }
        return result
    }
    private func persist(_ replacement: GateConfiguration) throws {
        try policyStore.write(JSONEncoder().encode(replacement), account: "gh")
        policy = replacement
        for editor in editors.values { editor.dismiss() }; editors.removeAll()
        grants.cancelAll(); grantsChanged([])
    }
    func editGate(_ data: Data) async throws {
        if let startupError { throw startupError }
        guard data.count <= 128 * 1024, !stopped else { throw AuthorizationFailure("Invalid gate edit.") }
        let edit = try JSONDecoder().decode(GateEdit.self, from: data)
        let replacement = try edit.applying(to: policy)
        guard edit.launcher == nil || launcherNames[edit.launcher!] != nil || policy.launchers[edit.launcher!] != nil else { throw AuthorizationFailure("Unknown Launcher.") }
        try await authenticate()
        guard !stopped, policy.revision == edit.revision else { throw AuthorizationFailure("The gate changed during review.") }
        try persist(replacement)
    }
    func setTouchID(_ enabled: Bool, revision: UUID) async throws {
        if let startupError { throw startupError }
        guard policy.revision == revision else { throw AuthorizationFailure("Settings changed.") }
        // Authenticate under the old policy before disabling it, and prove biometric
        // availability before enabling a preference that claims to require it.
        if enabled {
            let context = LAContext()
            guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil),
                  try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Require Touch ID for Automic Vault approvals") else { throw AuthorizationFailure("Biometric authentication is unavailable.") }
        } else { try await authenticate() }
        guard !stopped, policy.revision == revision else { throw AuthorizationFailure("Settings changed during authentication.") }
        try persist(GateConfiguration(defaultAccess: policy.defaultAccess, defaultDenial: policy.defaultDenial,
            launchers: policy.launchers, requireTouchID: enabled))
    }
    func controlTemporary(_ id: UUID, action: String) throws {
        guard !stopped else { throw AuthorizationFailure("Service stopped.") }
        switch action {
        case "end": _ = grants.cancel(id: id); denials.cancel(id)
        case "pause": _ = grants.setCountdownSuspended(id: id, suspended: true)
        case "resume": _ = grants.setCountdownSuspended(id: id, suspended: false)
        case "extend": _ = grants.addTenMinutes(id: id)
        default: throw AuthorizationFailure("Unknown temporary access action.")
        }
        grantsChanged(grants.snapshots().map(GrantSummary.init))
    }
    func cancel(_ execution: ProcessExecution) {
        for (id, entry) in pending where entry.request.evidence.target == execution { cancel(id, message: "Requester disconnected.") }
    }
    func cancelAll() { stopped = true; grants.cancelAll(); grantsChanged([]); for id in Array(pending.keys) { cancel(id, message: "Approval service stopped.") }; timer?.invalidate() }
    private func cancel(_ id: UUID, message: String) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        editors.removeValue(forKey: id)?.dismiss()
        order.removeAll { $0 == id }; cards.removeValue(forKey: id)?.close()
        entry.finish(.failure(AuthorizationFailure(message)), false)
        refreshCards()
    }
    private func expire() {
        grantsChanged(grants.snapshots().map(GrantSummary.init))
        for (id, entry) in pending {
            if denials.denies(launchers: entry.launchers, classification: entry.request.classification) { cancel(id, message: "Denied by temporary Launcher policy."); continue }
            if ContinuousClock.now >= entry.expires { cancel(id, message: "Approval expired."); continue }
            do { try entry.cancellation.validate(); try entry.request.evidence.target.validate() }
            catch { cancel(id, message: "Requester exited or changed.") }
        }
    }
    private func load(_ key: String) throws -> CredentialValue? {
        guard let data = try credentials.read(key) else { return nil }
        guard data.count <= 128 * 1024 else { throw AuthorizationFailure("Oversized stored credential.") }
        return try JSONDecoder().decode(CredentialValue.self, from: data)
    }
    private func configure(_ id: UUID) {
        guard let entry = pending[id], let launcher = entry.launchers.first, let card = cards[id], card.attachedSheet == nil else { return }
        let editor = GateEditor(policy: policy, launcher: launcher.requirement, name: launcher.name,
            runtime: launcher.runtime.secretGateAdmissionRequirement, combined: true) { [weak self] edit in
                guard let data = try? JSONEncoder().encode(edit) else { return }
                Task { @MainActor in try? await self?.decide(id: id, action: "configureAndAllow", configuration: data) }
            }
        editors[id] = editor
        card.beginSheet(editor.window)
    }
    private func refreshCards() {
        for id in order where cards[id] == nil {
            let slot = (cards.values.map(\.slot).max() ?? -1) + 1
            guard slot < 3, let entry = pending[id] else { break }
            let card = ApprovalCard(summary: summary(entry), slot: slot, details: { [weak self] in self?.openDetails() }, decide: { [weak self] action in
                if action == "configure" { self?.configure(id) }
                else { Task { @MainActor in try? await self?.decide(id: id, action: action, configuration: nil) } }
            })
            cards[id] = card; card.orderFrontRegardless()
        }
    }
}

@MainActor private final class ApprovalCard: NSPanel {
    let slot: Int
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let onDetails: () -> Void
    private let onDecide: (String) -> Void
    init(summary: ApprovalSummary, slot: Int, details: @escaping () -> Void, decide: @escaping (String) -> Void) {
        self.slot = slot; onDetails = details; onDecide = decide
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 700)
        super.init(contentRect: NSRect(x: screen.maxX - 400, y: screen.maxY - CGFloat(slot + 1) * 170, width: 380, height: 155), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Automic Vault 5"; level = .floating; isReleasedWhenClosed = false
        hidesOnDeactivate = false
        let title = NSTextField(wrappingLabelWithString: summary.title)
        title.font = .boldSystemFont(ofSize: 14)
        let label = NSTextField(wrappingLabelWithString: "\(summary.launcher) · \(summary.classification)\n\(Host.current().localizedName ?? "This Mac")")
        let allow = NSButton(title: "Allow", target: self, action: #selector(allowRequest))
        let deny = NSButton(title: "Deny", target: self, action: #selector(denyRequest))
        let detail = NSButton(title: "Details…", target: self, action: #selector(showDetails))
        more.addItem(withTitle: "More ▾")
        if summary.canGrantTenMinutes { more.addItem(withTitle: "Allow for 10 minutes"); more.lastItem?.representedObject = "allowTenMinutes" }
        if summary.canDenyTwoMinutes { more.addItem(withTitle: "Deny for 2 minutes"); more.lastItem?.representedObject = "denyTwoMinutes" }
        if summary.launcherRequirement != nil { more.addItem(withTitle: "Configure Gate…"); more.lastItem?.representedObject = "configure" }
        more.target = self; more.action = #selector(moreAction); more.isEnabled = more.numberOfItems > 1
        more.setAccessibilityLabel("Additional approval actions")
        let stack = NSStackView(views: [title, label, NSStackView(views: [deny, allow, more, detail])])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -16), stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 12)])
    }
    @objc private func moreAction() {
        if let action = more.selectedItem?.representedObject as? String { onDecide(action) }
    }
    @objc private func allowRequest() { onDecide("allow") }
    @objc private func denyRequest() { onDecide("deny") }
    @objc private func showDetails() { onDetails() }
}
