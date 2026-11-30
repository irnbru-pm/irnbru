import AppKit
import SwiftUI
import IrnBruUI
import IrnBruCore
import IrnBruAuthorization

@MainActor final class GitHubView: NSObject {
    let view = NSStackView()
    private let tool: String
    var newSigningAssignmentSlot: Int?
    private var isGPG: Bool { tool == "gpg" }
    private let addLauncher = NSButton()
    private var launcherMenuSnapshot: LauncherSettingsSnapshot?
    private let requests = NSPopUpButton()
    private var listsCredentials: Bool { ["gh", "gcloud", "cf", "doctl", "supabase", "vercel"].contains(tool) }
    lazy var accountTable: CredentialAccountsTable = {
        let columns: [String]
        switch tool {
        case "gh": columns = ["Account", "Host Default", "First saved", "Secret Exfiltrations"]
        case "gcloud": columns = ["Account"]
        case "doctl": columns = ["Context", "Status"]
        case "vercel": columns = ["Configuration", "Status"]
        default: columns = ["Profile", "Status"]
        }
        return CredentialAccountsTable(label: "\(CredentialTool(rawValue: tool)?.title ?? tool) credentials", columns: columns + ["iCloud Sync", "Available When Locked"])
    }()
    let oauthAccounts = NSTextField(wrappingLabelWithString: "Connect to the helper to view accounts.")
    private let details = NSTextView()
    private let approvalReason = NSTextField(wrappingLabelWithString: "")
    private let approvalScroll = NSScrollView()
    private let approvalActions = NSStackView()
    let history: NSHostingView<GateHistoryView>
    private var state: ApprovalSnapshot?
    private var fetch: UUID?
    private let peer: () -> EngineService?
    private var timer: Timer?
    private let timed = NSButton(title: "Allow for 2 minutes", target: nil, action: nil)
    private let allow = NSButton(title: "Allow once", target: nil, action: nil)
    private let deny = NSButton(title: "Deny", target: nil, action: nil)
    private let more = NSPopUpButton(frame: .zero, pullsDown: true)
    lazy var policyTable = GatePolicyTable(tool: GatePolicyTool(rawValue: tool) ?? .ssh) { [peer, tool] edits, completion in
        guard let service = peer(), let data = try? (edits.count == 1 ? JSONEncoder().encode(edits[0]) : JSONEncoder().encode(edits)) else { completion("Approval service unavailable."); return }
        service.editToolGate(data, tool: tool) { failure in Task { @MainActor in completion(failure) } }
    }
    let touchID = NSButton(checkboxWithTitle: "Require Touch ID for approvals on this Mac when available", target: nil, action: nil)
    private let temporary = NSStackView()
    private var editor: GateEditor?
    private var editingRequest: UUID?
    private var editingRevision: UUID?

    init(tool: String = "gh", history: NSHostingView<GateHistoryView> = NSHostingView(rootView: GateHistoryView(events: [])), peer: @escaping () -> EngineService?) {
        self.tool = tool
        self.history = history
        self.peer = peer
        super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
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
        timed.target = self; timed.action = #selector(approveTimed)
        allow.target = self; allow.action = #selector(approve)
        deny.target = self; deny.action = #selector(reject)
        more.target = self; more.action = #selector(moreAction)
        more.setAccessibilityLabel("Additional approval actions")
        touchID.isEnabled = false
        touchID.isHidden = tool != "gh"
        touchID.target = self; touchID.action = #selector(setTouchID)
        temporary.orientation = .vertical; temporary.alignment = .leading; temporary.spacing = 6
        for button in [deny, allow, timed, more] { approvalActions.addArrangedSubview(button) }
        addLauncher.bezelStyle = .accessoryBarAction
        addLauncher.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add Verified Launcher")
        addLauncher.setAccessibilityLabel("Add Verified Launcher")
        addLauncher.toolTip = "Add Verified Launcher"
        addLauncher.target = self; addLauncher.action = #selector(showLauncherMenu)
        if listsCredentials || tool == "aws" {
            let scope = NSTextField(wrappingLabelWithString: "These controls apply to all credentials for this tool.")
            scope.textColor = .secondaryLabelColor
            view.addArrangedSubview(scope)
        }
        if !isGPG {
            view.addArrangedSubview(policyTable)
            policyTable.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        approvalReason.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        for item in [addLauncher, touchID, requests, approvalReason, scroll,
                     approvalActions, temporary] { view.addArrangedSubview(item) }
        approvalReason.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        selectRequest()
    }
    private func showFailure(_ message: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    @objc private func showLauncherMenu() {
        guard let peer = peer() else { showFailure("Connect to the menu helper to add a launcher."); return }
        addLauncher.isEnabled = false
        peer.launcherSettings { [weak self] data, failure in Task { @MainActor in
            guard let self else { return }
            self.addLauncher.isEnabled = true
            guard self.addLauncher.window != nil else { return }
            guard let data, let snapshot = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                self.showFailure(failure ?? "Launcher settings unavailable.")
                return
            }
            self.launcherMenuSnapshot = snapshot
            let menu = NSMenu()
            VerifiedLaunchersView.fillMenu(menu, target: self, action: #selector(GitHubView.addSelectedLauncher(_:)), snapshot: snapshot)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: self.addLauncher.bounds.minY), in: self.addLauncher)
        } }
    }

    @objc private func addSelectedLauncher(_ item: NSMenuItem) {
        guard let snapshot = launcherMenuSnapshot, let window = view.window, let service = peer() else { return }
        addLauncher.isEnabled = false
        Task {
            defer { addLauncher.isEnabled = true }
            do {
                var next = snapshot.settings
                let id: String
                if let savedID = item.representedObject as? String {
                    id = savedID
                } else {
                    let url: URL
                    if let preset = try VerifiedLaunchersView.presetURL(item.title) { url = preset }
                    else {
                        let panel = NSOpenPanel()
                        panel.prompt = "Add Launcher"
                        guard await panel.beginSheetModal(for: window) == .OK, let selected = panel.url else { return }
                        url = selected
                    }
                    let scan = try await VerifiedLaunchersView.scanLauncher(url, preset: item.title)
                    id = scan.requirement
                    if next.launchers[id] == nil {
                        var preferences = VerifiedLaunchersView.presetDefaults(item.title, from: scan.preferences)
                        if preferences.allowLibraryValidationDisabled == true {
                            guard await VerifiedLaunchersView.confirmLauncherException(preferences, in: window) else { return }
                        }
                        preferences.listedTools = []
                        next.launchers[id] = preferences.forStorage()
                    }
                }
                if isGPG {
                    guard let slot = newSigningAssignmentSlot else { return }
                    if next.launchers[id]?.automaticSigningSlot == nil { next.launchers[id]?.automaticSigningSlot = slot }
                } else { next.addReference(id, to: tool) }
                if next != snapshot.settings {
                    let data = try JSONEncoder().encode(next)
                    let failure: String? = await withCheckedContinuation { continuation in
                        service.setLauncherSettings(data) { continuation.resume(returning: $0) }
                    }
                    if let failure { throw AuthorizationFailure(failure) }
                }
                VerifiedLaunchersView.remember([id])
                refresh()
            } catch {
                self.showFailure(error.localizedDescription)
            }
        }
    }

    func stopRefreshing() { timer?.invalidate(); timer = nil; editor?.dismiss(); if !isGPG { policyTable.dismiss() } }
    func invalidate() {
        fetch = nil; state = nil
        history.rootView = GateHistoryView(events: [])
        if listsCredentials { accountTable.update([]); oauthAccounts.isHidden = false }
        oauthAccounts.stringValue = "Connect to the helper to view accounts."
        touchID.isEnabled = false
        timed.isEnabled = false; allow.isEnabled = false; deny.isEnabled = false; more.isEnabled = false
        editor?.dismiss(); editor = nil; editingRevision = nil; editingRequest = nil
        if !isGPG { policyTable.dismiss() }
    }
    func refresh() {
        guard fetch == nil, let peer = peer() else { return }
        let token = UUID(); fetch = token
        peer.toolApprovalState(tool) { [weak self] data, _ in
            Task { @MainActor in
                guard let self, self.fetch == token else { return }; self.fetch = nil
                guard let data, data.count <= 1024 * 1024, let snapshot = try? JSONDecoder().decode(ApprovalSnapshot.self, from: data) else {
                    self.timed.isEnabled = false; self.allow.isEnabled = false; self.deny.isEnabled = false; self.more.isEnabled = false
                    return
                }
                self.render(snapshot)
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.fetch == token else { return }
            self.fetch = nil
            self.timed.isEnabled = false; self.allow.isEnabled = false; self.deny.isEnabled = false; self.more.isEnabled = false
        }
    }
    private func credentialRows(_ snapshot: ApprovalSnapshot) -> [CredentialAccountsTable.Row] {
        if tool == "gh" {
            let entries = snapshot.githubCredentials ?? []
            let since = snapshot.githubTrackingSince.map { " since " + $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            accountTable.table.tableColumn(withIdentifier: .init("Secret Exfiltrations"))?.headerToolTip = "Tokens returned to gh auth token on this Mac" + since + "."
            let accounts = snapshot.githubAccounts ?? snapshot.credentials.map { GitHubAccountRow(key: $0) }
            return accounts.map { account in
                let keys = account.credentialKeys
                let summaries = entries.filter { keys.contains($0.name) }
                let created = summaries.compactMap(\.created).min()
                let saved = created.map { $0.formatted(date: .abbreviated, time: .omitted) + " (" + $0.formatted(.relative(presentation: .numeric)) + ")" } ?? "Unknown"
                let count = snapshot.githubTokenReturns.map { counts in keys.reduce(0) { $0 + counts[$1, default: 0] }.formatted() } ?? "—"
                func setting(_ field: KeyPath<SecretSummary, String>) -> String {
                    let values = Set(summaries.map { $0[keyPath: field] })
                    return values.count > 1 ? "Mixed" : values.first ?? "Unknown"
                }
                return .init(id: account.key, title: account.title, details: [account.defaultHost ?? "—",
                    saved, count, setting(\.iCloudSync), setting(\.availableWhenLocked)], aliases: keys)
            }
        }
        return snapshot.credentials.sorted().enumerated().map { index, id in
            let title: String
            switch (tool, id) {
            case ("supabase", "supabase"), ("cf", "default"): title = "Default Profile"
            case ("doctl", "default"): title = "Default Context"
            case ("vercel", _): title = "Configuration \(index + 1)"
            default: title = id
            }
            let entry = snapshot.profileCredentials?[id]
            let details = tool == "gcloud" ? [] : ["Authenticated ✓"]
            return .init(id: id, title: title, details: details + [entry?.iCloudSync ?? "Unknown", entry?.availableWhenLocked ?? "Unknown"])
        }
    }

    func render(_ snapshot: ApprovalSnapshot) {
        if let revision = editingRevision, revision != snapshot.policy.revision || editingRequest.map({ id in !snapshot.requests.contains { $0.id == id } }) == true {
            editor?.dismiss(); editor = nil; editingRevision = nil; editingRequest = nil
            showFailure("Request handled or gate changed. The draft was not saved.")
        }
        let selected = selectedID
        if tool == "fly" {
            var labels = snapshot.credentials
            if let index = labels.firstIndex(of: FlyContext.loginLabel) {
                labels[index] = "Authenticated ✓"
            } else if labels.isEmpty {
                labels.append("No saved Fly.io login.")
            }
            oauthAccounts.stringValue = labels.joined(separator: "\n")
        }
        if listsCredentials {
            let rows = credentialRows(snapshot)
            accountTable.update(rows)
            oauthAccounts.isHidden = !rows.isEmpty
            oauthAccounts.stringValue = tool == "gcloud" ? "No Google accounts." : "No saved login."
        } else if CredentialTool(rawValue: tool)?.usesCloudSession == true {
            oauthAccounts.stringValue = snapshot.credentials.isEmpty ? "No saved login." : "Authenticated ✓"
        }
        state = snapshot
        requests.removeAllItems()
        for request in snapshot.requests {
            requests.addItem(withTitle: "\(request.launcher) · \(request.classification)")
            requests.lastItem?.representedObject = request.id.uuidString
        }
        if let index = snapshot.requests.firstIndex(where: { $0.id == selected }) { requests.selectItem(at: index) }
        if !isGPG { policyTable.update(snapshot) }
        touchID.isEnabled = true
        touchID.state = snapshot.policy.requireTouchID ? .on : .off
        let events = snapshot.history ?? []
        if history.rootView.events != events { history.rootView = GateHistoryView(events: events) }
        selectRequest()
        for item in temporary.arrangedSubviews { temporary.removeArrangedSubview(item); item.removeFromSuperview() }
        for grant in snapshot.grants {
            let label = NSTextField(labelWithString: "\(grant.name) · \(grant.remaining)s")
            temporary.addArrangedSubview(NSStackView(views: [label,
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
        Task { @MainActor in
            if let failure { self?.showFailure(failure) }
            self?.refresh()
        }
    } }
    private var selectedID: UUID? { (requests.selectedItem?.representedObject as? String).flatMap(UUID.init(uuidString:)) }
    private var selected: ApprovalSummary? { state?.requests.first { $0.id == selectedID } }
    @objc private func selectRequest() {
        let empty = requests.numberOfItems == 0
        requests.isHidden = empty; approvalScroll.isHidden = empty; approvalActions.isHidden = empty
        approvalReason.stringValue = selected?.approvalReason ?? ""
        approvalReason.isHidden = approvalReason.stringValue.isEmpty
        details.string = selected.map { [$0.title, $0.windowNotice, $0.details].compactMap { $0 }.joined(separator: "\n\n") } ?? ""
        allow.title = selected?.primaryAllowTitle ?? "Allow once"
        timed.isHidden = selected?.offersWindowChoice != true
        timed.isEnabled = !timed.isHidden
        allow.isEnabled = selected != nil; deny.isEnabled = selected != nil
        more.removeAllItems(); more.addItem(withTitle: "More ▾")
        if selected?.canDenyTwoMinutes == true { more.addItem(withTitle: "Deny for 2 minutes"); more.lastItem?.representedObject = "denyTwoMinutes" }
        if selected?.configurableParents?.isEmpty == false { more.addItem(withTitle: "Configure Gate…"); more.lastItem?.representedObject = "configure" }
        more.isEnabled = more.numberOfItems > 1
        more.isHidden = isGPG
    }
    @objc private func moreAction() {
        guard let action = more.selectedItem?.representedObject as? String else { return }
        if action == "configure" { showEditor() } else { decide(action) }
    }
    private func showEditor() {
        guard let state, let window = view.window, window.attachedSheet == nil else { return }
        guard let request = selected, let parents = request.configurableParents, !parents.isEmpty else { return }
        editingRequest = request.id; editingRevision = state.policy.revision
        editor = GateEditor(policy: state.policy, tool: GatePolicyTool(rawValue: tool) ?? .ssh, parents: parents) { [weak self] edit in
            guard let self, let data = try? JSONEncoder().encode(edit) else { return }
            self.editingRequest = nil; self.editingRevision = nil
            self.sendDecision(request.id, action: "configureAndAllow", configuration: data)
        }
        window.beginSheet(editor!.window)
    }
    @objc private func setTouchID() {
        guard let state else { return }
        peer()?.setApprovalTouchID(touchID.state == .on, revision: state.policy.revision.uuidString, reply: completion)
    }
    @objc private func approve() { if let selected { decide(selected.primaryAllowAction) } }
    @objc private func approveTimed() { decide("allowTwoMinutes") }
    @objc private func reject() { decide("deny") }
    private func decide(_ action: String) {
        guard let id = selectedID else { return }
        timed.isEnabled = false; allow.isEnabled = false; deny.isEnabled = false; more.isEnabled = false
        sendDecision(id, action: action, configuration: nil)
    }
    private func sendDecision(_ id: UUID, action: String, configuration: Data?) {
        peer()?.decideToolApproval(id.uuidString, tool: tool, action: action, configuration: configuration, reply: completion)
    }
}
