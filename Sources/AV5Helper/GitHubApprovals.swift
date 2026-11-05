import AppKit
import LocalAuthentication
import AV5Authorization

@MainActor final class GitHubApprovals {
    private struct Pending {
        let request: CredentialRequest
        let cancellation: RequestCancellation
        let policyRevision: UUID
        let expires: ContinuousClock.Instant
        let finish: (Result<String?, Error>, Bool) -> Void
    }
    private let credentials = VaultStore()
    private let policyStore = VaultStore(service: "com.automicvault.av5.gate-policy")
    private var policy = GateConfiguration()
    private var startupError: Error?
    private var pending: [UUID: Pending] = [:]
    private var order: [UUID] = []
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
        // Until script-capability and retained-provenance validation are integrated,
        // every operation is reviewed. No incomplete ancestry can gain automatic authority.
        if policy.decision(for: request) == .deny { throw AuthorizationFailure("Denied by GitHub gate policy.") }
        pending[request.id] = Pending(request: request, cancellation: cancellation, policyRevision: policy.revision,
                                      expires: .now.advanced(by: .seconds(300)), finish: finish)
        order.append(request.id)
        notify(); refreshCards()
    }
    func snapshot() throws -> Data {
        let summaries = order.compactMap { pending[$0].map(summary) }
        let names = try credentials.names()
        return try JSONEncoder().encode(ApprovalSnapshot(requests: summaries, credentials: names, policy: policy, error: startupError?.localizedDescription))
    }
    private func summary(_ entry: Pending) -> ApprovalSummary {
        let r = entry.request
        let command = redactedAuthorizationArguments(tool: "gh", arguments: r.evidence.arguments).joined(separator: " ")
        let chain = ([r.evidence.target] + r.evidence.ancestors).map { "\($0.pid): \($0.path)" }.joined(separator: "\n")
        let title = r.operation == .save ? "Save GitHub credential?" : r.operation == .delete ? "Delete GitHub credential?" : r.classification == .secretDump ? "Disclose GitHub token?" : "Allow GitHub credential use?"
        return ApprovalSummary(id: r.id, title: title, credential: r.key,
            launcher: r.evidence.launchers.first?.name ?? "Unverified Launcher",
            classification: r.operation == .use ? operationClassificationTitle(r.classification) : "Credential \(r.operation.rawValue)",
            details: "\(Host.current().localizedName ?? "This Mac")\nCredential: \(r.key)\nCommand: gh \(command)\nWorking directory: \(r.evidence.workingDirectory)\n\nLive launch chain:\n\(chain)\n\nApproving gives this Target control of the credential in its memory.\(r.classification == .unknown ? " This command is unclassified and may disclose the token." : "")",
            canGrantTenMinutes: false, canDenyTwoMinutes: false)
    }
    func decide(id: UUID, action: String, configuration: Data?) async throws {
        guard let entry = pending.removeValue(forKey: id) else { throw AuthorizationFailure("Request is no longer pending.") }
        order.removeAll { $0 == id }; cards.removeValue(forKey: id)?.close(); refreshCards()
        do {
            guard action == "allow" || action == "deny" || action == "configureAndAllow" else { throw AuthorizationFailure("Unsupported approval action.") }
            if action == "deny" { throw AuthorizationFailure("Denied by user.") }
            if policy.requireTouchID {
                let context = LAContext()
                var error: NSError?
                if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
                    guard try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Approve this GitHub credential request") else { throw AuthorizationFailure("Authentication failed.") }
                }
            }
            guard ContinuousClock.now < entry.expires else { throw AuthorizationFailure("Approval expired.") }
            let replacement: GateConfiguration?
            if action == "configureAndAllow" {
                guard let configuration, configuration.count <= 128 * 1024 else { throw AuthorizationFailure("Invalid reviewed policy.") }
                let decoded = try JSONDecoder().decode(GateConfiguration.self, from: configuration)
                try decoded.validate()
                guard decoded.requireTouchID == policy.requireTouchID else { throw AuthorizationFailure("Authentication settings require a separate change.") }
                replacement = decoded
            } else { replacement = nil }
            let result: String? = try AuthorizationTransaction.fulfill(request: entry.request, cancellation: entry.cancellation,
                expectedPolicyRevision: entry.policyRevision, currentPolicyRevision: { self.policy.revision },
                currentCredentialRevision: { try self.load(entry.request.key)?.revision },
                validateExecution: { try entry.request.evidence.validate() },
                persistReviewedPolicy: replacement.map { replacement in {
                    try self.policyStore.write(JSONEncoder().encode(replacement), account: "gh")
                    self.policy = replacement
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
            entry.finish(.success(result), true)
        } catch {
            entry.finish(.failure(error), true)
            throw error
        }
    }
    func cancel(_ execution: ProcessExecution) {
        for (id, entry) in pending where entry.request.evidence.target == execution { cancel(id, message: "Requester disconnected.") }
    }
    func cancelAll() { for id in Array(pending.keys) { cancel(id, message: "Approval service stopped.") }; timer?.invalidate() }
    private func cancel(_ id: UUID, message: String) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        order.removeAll { $0 == id }; cards.removeValue(forKey: id)?.close()
        entry.finish(.failure(AuthorizationFailure(message)), false)
        refreshCards()
    }
    private func expire() {
        for (id, entry) in pending {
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
    private func refreshCards() {
        for id in order where cards[id] == nil {
            let slot = (cards.values.map(\.slot).max() ?? -1) + 1
            guard slot < 3, let entry = pending[id] else { break }
            let card = ApprovalCard(summary: summary(entry), slot: slot, details: { [weak self] in self?.openDetails() }, decide: { [weak self] action in
                Task { @MainActor in try? await self?.decide(id: id, action: action, configuration: nil) }
            })
            cards[id] = card; card.orderFrontRegardless()
        }
    }
}

@MainActor private final class ApprovalCard: NSPanel {
    let slot: Int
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
        let stack = NSStackView(views: [title, label, NSStackView(views: [deny, allow, detail])])
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false; contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor, constant: 16), stack.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor, constant: -16), stack.topAnchor.constraint(equalTo: contentView!.topAnchor, constant: 12)])
    }
    @objc private func allowRequest() { onDecide("allow") }
    @objc private func denyRequest() { onDecide("deny") }
    @objc private func showDetails() { onDetails() }
}
