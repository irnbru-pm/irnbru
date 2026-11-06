import AppKit
import AV5UI
import AV5Core
import AV5Authorization

@MainActor final class GitHubView: NSObject {
    let view = NSStackView()
    private let tool: String
    private let toolName: String
    private let requests = NSPopUpButton()
    private let credentials = NSTextField(wrappingLabelWithString: "GitHub credentials unavailable")
    private let details = NSTextView()
    private let approvalScroll = NSScrollView()
    private let approvalActions = NSStackView()
    private let emptyApprovals = NSTextField(labelWithString: "No pending approvals.")
    private let error = NSTextField(wrappingLabelWithString: "")
    private var state: ApprovalSnapshot?
    private var fetch: UUID?
    private let peer: () -> EngineService?
    private var timer: Timer?
    private let allow = NSButton(title: "Allow", target: nil, action: nil)
    private let deny = NSButton(title: "Deny", target: nil, action: nil)
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    private let rules = NSPopUpButton()
    let touchID = NSButton(checkboxWithTitle: "Require Touch ID for approvals on this Mac when available", target: nil, action: nil)
    private let temporary = NSStackView()
    private var editor: GateEditor?
    private var editingRequest: UUID?
    private var editingRevision: UUID?

    init(tool: String = "gh", peer: @escaping () -> EngineService?) {
        self.tool = tool; toolName = tool == "gh" ? "GitHub CLI" : tool == "aws" ? "AWS CLI" : tool == "gpg" ? "GPG Signing" : "SSH Agent"
        self.peer = peer
        super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        let title = NSTextField(labelWithString: "\(toolName) · Credentials and approvals")
        title.font = .boldSystemFont(ofSize: 16)
        requests.target = self; requests.action = #selector(selectRequest)
        requests.setAccessibilityLabel("Pending approval")
        details.isEditable = false; details.isSelectable = true
        details.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        let scroll = approvalScroll; scroll.documentView = details; scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 200).isActive = true
        details.autoresizingMask = [.width]; details.isVerticallyResizable = true
        details.textContainer?.widthTracksTextView = true
        allow.target = self; allow.action = #selector(approve)
        deny.target = self; deny.action = #selector(reject)
        more.target = self; more.action = #selector(moreAction)
        more.setAccessibilityLabel("Additional approval actions")
        rules.setAccessibilityLabel("\(toolName) policy rule")
        let edit = NSButton(title: "Edit Gate…", target: self, action: #selector(editGate))
        touchID.isHidden = tool != "gh"
        touchID.target = self; touchID.action = #selector(setTouchID)
        temporary.orientation = .vertical; temporary.alignment = .leading; temporary.spacing = 6
        error.textColor = .systemRed
        for button in [deny, allow, more] { approvalActions.addArrangedSubview(button) }
        emptyApprovals.textColor = .secondaryLabelColor
        for item in [title, credentials, NSStackView(views: [rules, edit]), touchID, emptyApprovals, requests, scroll,
                     approvalActions, temporary, error] { view.addArrangedSubview(item) }
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        selectRequest()
    }
    func stopRefreshing() { timer?.invalidate(); timer = nil; editor?.dismiss() }
    func refresh() {
        guard fetch == nil, let peer = peer() else { return }
        let token = UUID(); fetch = token
        peer.toolApprovalState(tool) { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.fetch == token else { return }; self.fetch = nil
                guard let data, data.count <= 1024 * 1024, let snapshot = try? JSONDecoder().decode(ApprovalSnapshot.self, from: data) else {
                    self.error.stringValue = failure ?? "Invalid approval state."
                    self.allow.isEnabled = false; self.deny.isEnabled = false; self.more.isEnabled = false
                    return
                }
                self.render(snapshot)
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.fetch == token else { return }
            self.fetch = nil
            self.allow.isEnabled = false; self.deny.isEnabled = false; self.more.isEnabled = false
            self.error.stringValue = "Approval service did not respond."
        }
    }
    private func render(_ snapshot: ApprovalSnapshot) {
        let empty = snapshot.requests.isEmpty
        emptyApprovals.isHidden = !empty
        requests.isHidden = empty; approvalScroll.isHidden = empty; approvalActions.isHidden = empty
        if let revision = editingRevision, revision != snapshot.policy.revision || editingRequest.map({ id in !snapshot.requests.contains { $0.id == id } }) == true {
            editor?.dismiss(); editor = nil; editingRevision = nil; editingRequest = nil
            error.stringValue = "Request handled or gate changed. The draft was not saved."
        }
        let selected = selectedID
        let selectedRule = rules.selectedItem?.representedObject as? String
        state = snapshot
        credentials.stringValue = snapshot.credentials.isEmpty ? (tool == "gh" ? "No AV5 credentials. Add one with the managed gh auth login command." : tool == "aws" ? "No AWS credentials. Use Add Credentials… above." : "No signing credentials. Add a key above.") : "Credentials: " + snapshot.credentials.joined(separator: ", ")
        requests.removeAllItems()
        for request in snapshot.requests {
            requests.addItem(withTitle: "\(request.launcher) · \(request.classification)")
            requests.lastItem?.representedObject = request.id.uuidString
        }
        if let index = snapshot.requests.firstIndex(where: { $0.id == selected }) { requests.selectItem(at: index) }
        rules.removeAllItems(); rules.addItem(withTitle: "Default: " + (tool.hasPrefix("ssh-agent/") && snapshot.policy.defaultAccess == .fullExceptSecretDumps ? "Allow Authentication" : tool == "gpg" && snapshot.policy.defaultAccess == .readOnlyAndLocalWrites ? "Allow Signing" : snapshot.policy.defaultAccess.title))
        for requirement in Set(snapshot.launcherNames.keys).union(snapshot.policy.launchers.keys).sorted() {
            rules.addItem(withTitle: snapshot.launcherNames[requirement] ?? requirement)
            rules.lastItem?.representedObject = requirement
        }
        if let selectedRule, let item = rules.itemArray.first(where: { $0.representedObject as? String == selectedRule }) { rules.select(item) }
        touchID.state = snapshot.policy.requireTouchID ? .on : .off
        if let failure = snapshot.error { error.stringValue = failure }
        selectRequest()
        for item in temporary.arrangedSubviews { temporary.removeArrangedSubview(item); item.removeFromSuperview() }
        for grant in snapshot.grants {
            let label = NSTextField(labelWithString: "\(grant.name) · \(grant.task) · \(Int(grant.remaining))s\(grant.suspended ? " · Paused" : " · Write Access")")
            temporary.addArrangedSubview(NSStackView(views: [label,
                control("+10 min", id: grant.id, action: "extend"),
                control(grant.suspended ? "Resume" : "Pause", id: grant.id, action: grant.suspended ? "resume" : "pause"),
                control("End", id: grant.id, action: "end")]))
        }
        for denial in snapshot.denials {
            temporary.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: "Temporary denial · " + denial.name), control("End", id: denial.id, action: "end")]))
        }
    }
    private func control(_ title: String, id: UUID, action: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(temporaryAction(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(id.uuidString + ":" + action)
        return button
    }
    @objc private func temporaryAction(_ sender: NSButton) {
        let parts = sender.identifier!.rawValue.split(separator: ":").map(String.init)
        peer()?.controlToolTemporary(parts[0], tool: tool, action: parts[1], reply: completion)
    }
    private var completion: @Sendable (String?) -> Void { { [weak self] failure in
        Task { @MainActor in self?.error.stringValue = failure ?? ""; self?.refresh() }
    } }
    private var selectedID: UUID? { (requests.selectedItem?.representedObject as? String).flatMap(UUID.init(uuidString:)) }
    private var selected: ApprovalSummary? { state?.requests.first { $0.id == selectedID } }
    @objc private func selectRequest() {
        details.string = selected.map { "\($0.title)\n\n\($0.details)" } ?? "No pending \(toolName) approvals."
        allow.isEnabled = selected != nil; deny.isEnabled = selected != nil
        more.removeAllItems(); more.addItem(withTitle: "More ▾")
        if selected?.canGrantTenMinutes == true { more.addItem(withTitle: "Allow for 10 minutes"); more.lastItem?.representedObject = "allowTenMinutes" }
        if selected?.canDenyTwoMinutes == true { more.addItem(withTitle: "Deny for 2 minutes"); more.lastItem?.representedObject = "denyTwoMinutes" }
        if selected?.launcherRequirement != nil { more.addItem(withTitle: "Configure Gate…"); more.lastItem?.representedObject = "configure" }
        more.isEnabled = more.numberOfItems > 1
    }
    @objc private func moreAction() {
        guard let action = more.selectedItem?.representedObject as? String else { return }
        if action == "configure" { showEditor(combined: true) } else { decide(action) }
    }
    @objc private func editGate() { showEditor(combined: false) }
    private func showEditor(combined: Bool) {
        guard let state, let window = view.window, window.attachedSheet == nil else { return }
        let request = combined ? selected : nil
        let launcher = combined ? request?.launcherRequirement : rules.selectedItem?.representedObject as? String
        if combined && launcher == nil { return }
        editingRequest = request?.id; editingRevision = state.policy.revision
        editor = GateEditor(policy: state.policy, launcher: launcher, name: request?.launcher ?? state.launcherNames[launcher ?? ""] ?? "Launcher", runtime: request?.launcherRuntime, combined: combined, tool: tool == "gh" ? .gh : tool == "aws" ? .aws : tool == "gpg" ? .gpg : .ssh) { [weak self] edit in
            guard let self, let data = try? JSONEncoder().encode(edit) else { return }
            self.editingRequest = nil; self.editingRevision = nil
            if let request { self.peer()?.decideToolApproval(request.id.uuidString, tool: self.tool, action: "configureAndAllow", configuration: data, reply: self.completion) }
            else { self.peer()?.editToolGate(data, tool: self.tool, reply: self.completion) }
        }
        window.beginSheet(editor!.window)
    }
    @objc private func setTouchID() {
        guard let state else { return }
        peer()?.setApprovalTouchID(touchID.state == .on, revision: state.policy.revision.uuidString, reply: completion)
    }
    @objc private func approve() { decide("allow") }
    @objc private func reject() { decide("deny") }
    private func decide(_ action: String) {
        guard let id = selectedID, let peer = peer() else { return }
        allow.isEnabled = false; deny.isEnabled = false; more.isEnabled = false
        peer.decideToolApproval(id.uuidString, tool: tool, action: action, configuration: nil, reply: completion)
    }
}
