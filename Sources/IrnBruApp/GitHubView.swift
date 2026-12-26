import AppKit
import SwiftUI
import IrnBruUI
import IrnBruCore
import IrnBruAuthorization

struct GitHubAPISetting: View {
    @State private var enabled = AppPreferences.useGitHubCLI

    var body: some View {
        Toggle(isOn: $enabled) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Use gh for IrnBru’s GitHub API requests")
                Text("IrnBru uses the default profile provided by gh to avoid counting against your anonymous rate limit.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.checkbox)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: enabled) { AppPreferences.useGitHubCLI = enabled }
    }
}

@MainActor final class GitHubView: NSObject {
    let view = NSStackView()
    private let tool: String
    var newSigningAssignmentSlot: Int?
    private var scoped: Bool { CredentialTool(rawValue: tool)?.hasCredentialGates == true }
    private(set) var selectedGate: String?
    private var activeGate: String? { scoped ? selectedGate : tool }
    private let selectionNotice = NSTextField(wrappingLabelWithString: "Select a credential to configure launcher access.")

    func selectCredential(_ id: String?) {
        guard let owner = CredentialTool(rawValue: tool), owner.hasCredentialGates else { return }
        let next = id.map { owner.gateID(profile: $0) }
        guard selectedGate != next else { return }
        selectedGate = next
        fetch = nil
        launcherMenuSnapshot = nil
        for item in temporary.arrangedSubviews { item.removeFromSuperview() }
        policyTable.clearSelection()
        policyTable.isHidden = true
        addLauncher.isHidden = true
        selectionNotice.isHidden = false
        selectionNotice.stringValue = next == nil ? "Select a credential to configure launcher access." : "Loading launcher access…"
        refresh()
    }

    private var isGPG: Bool { tool == "gpg" }
    private let addLauncher = NSButton()
    private var launcherMenuSnapshot: LauncherSettingsSnapshot?
    private var listsCredentials: Bool { ["gh", "gcloud", "cf", "doctl", "hog", "supabase", "vercel"].contains(tool) }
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
    let history: NSHostingView<GateHistoryView>
    private var submitting = Set<UUID>()
    var openGrantCountChanged: ((Int) -> Void)?
    private var state: ApprovalSnapshot?
    private var fetch: UUID?
    private let peer: () -> EngineService?
    private var timer: Timer?
    lazy var policyTable = GatePolicyTable(tool: GatePolicyTool(rawValue: tool) ?? .ssh) { [weak self] edits, completion in
        guard let self, let tool = self.activeGate, let service = self.peer(), let data = try? (edits.count == 1 ? JSONEncoder().encode(edits[0]) : JSONEncoder().encode(edits)) else { completion("Approval service unavailable."); return }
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
        touchID.isEnabled = false
        touchID.isHidden = tool != "gh"
        touchID.target = self; touchID.action = #selector(setTouchID)
        temporary.orientation = .vertical; temporary.alignment = .leading; temporary.spacing = 6
        addLauncher.bezelStyle = .accessoryBarAction
        addLauncher.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Add Verified Launcher")
        addLauncher.setAccessibilityLabel("Add Verified Launcher")
        addLauncher.toolTip = "Add Verified Launcher"
        addLauncher.target = self; addLauncher.action = #selector(showLauncherMenu)
        if scoped {
            policyTable.isHidden = true
            addLauncher.isHidden = true
            selectionNotice.textColor = .secondaryLabelColor
            view.addArrangedSubview(selectionNotice)
        } else if tool == "az" || tool == "firebase" {
            let scope = tool == "az" ? "These rules apply to all accounts and tenants in the AzureCloud cache. Selecting a subscription does not limit launcher access." : "These rules apply to all Firebase accounts, including additional logins."
            let label = NSTextField(wrappingLabelWithString: scope)
            label.textColor = .secondaryLabelColor
            view.addArrangedSubview(label)
            label.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        if !isGPG {
            view.addArrangedSubview(policyTable)
            policyTable.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        for item in [addLauncher, touchID, temporary] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }
    private func showFailure(_ message: String) {
        guard let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    @objc private func showLauncherMenu() {
        guard let target = activeGate, let peer = peer() else { showFailure("Connect to the menu helper to add a launcher."); return }
        addLauncher.isEnabled = false
        peer.launcherSettings { [weak self] data, failure in Task { @MainActor in
            guard let self else { return }
            self.addLauncher.isEnabled = true
            guard self.activeGate == target, self.addLauncher.window != nil else { return }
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
        guard let target = activeGate, let snapshot = launcherMenuSnapshot, let window = view.window, let service = peer() else { return }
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
                    let preset = (item.representedObject as? VerifiedLaunchersView.Preset)?.name
                    if let preset, let located = VerifiedLaunchersView.presetURL(preset) { url = located }
                    else {
                        let panel = NSOpenPanel()
                        panel.prompt = "Add Launcher"
                        guard await panel.beginSheetModal(for: window) == .OK, let selected = panel.url else { return }
                        url = selected
                    }
                    let scan = try await VerifiedLaunchersView.scanLauncher(url, preset: preset)
                    id = scan.requirement
                    if next.launchers[id] == nil {
                        var preferences = VerifiedLaunchersView.presetDefaults(preset, from: scan.preferences)
                        if preferences.allowLibraryValidationDisabled == true {
                            guard await VerifiedLaunchersView.confirmLauncherException(preferences, in: window) else { return }
                        }
                        preferences.allowedIntermediaries = LauncherSettings.defaultIntermediaries(for: id)
                        preferences.listedTools = []
                        next.launchers[id] = preferences.forStorage()
                    } else if let path = scan.preferences.protectedToolPath {
                        next.launchers[id]?.protectedToolPath = path
                    }
                }
                if isGPG {
                    guard let slot = newSigningAssignmentSlot else { return }
                    if next.launchers[id]?.automaticSigningSlot == nil { next.launchers[id]?.automaticSigningSlot = slot }
                } else {
                    guard target == activeGate else { return }
                    next.addReference(id, to: target)
                }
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

    func stopRefreshing() { timer?.invalidate(); timer = nil; editor?.dismiss() }
    func invalidate() {
        openGrantCountChanged?(0)
        fetch = nil; state = nil
        history.rootView = GateHistoryView(events: [])
        if listsCredentials { accountTable.update([]); oauthAccounts.isHidden = false }
        oauthAccounts.stringValue = "Connect to the helper to view accounts."
        touchID.isEnabled = false
        submitting.removeAll()
        editor?.dismiss(); editor = nil; editingRevision = nil; editingRequest = nil
    }
    private func disableApprovalActions() {
        if scoped, selectedGate != nil {
            policyTable.isHidden = true
            addLauncher.isHidden = true
            selectionNotice.isHidden = false
            selectionNotice.stringValue = "Launcher access unavailable. Reconnecting…"
        }
        history.rootView.actionsEnabled = false
        openGrantCountChanged?(0)
    }

    func refresh() {
        guard fetch == nil, let peer = peer() else { return }
        let token = UUID(); fetch = token
        peer.toolApprovalState(activeGate ?? tool) { [weak self] data, _ in
            Task { @MainActor in
                guard let self, self.fetch == token else { return }; self.fetch = nil
                guard let data, data.count <= 1024 * 1024, let snapshot = try? JSONDecoder().decode(ApprovalSnapshot.self, from: data) else {
                    self.disableApprovalActions()
                    return
                }
                self.render(snapshot)
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.fetch == token else { return }
            self.fetch = nil
            self.disableApprovalActions()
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
            case ("hog", _): title = id.prefix(2).uppercased() + " · Project " + (id.split(separator: ".").last.map(String.init) ?? id)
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
        if let revision = editingRevision, let id = editingRequest,
           revision != (snapshot.requestPolicies[id] ?? snapshot.policy).revision || !snapshot.requests.contains(where: { $0.id == id }) {
            editor?.dismiss(); editor = nil; editingRevision = nil; editingRequest = nil
            showFailure("Request handled or gate changed. The draft was not saved.")
        }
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
        openGrantCountChanged?(snapshot.grants.count)
        state = snapshot
        if !isGPG, !scoped || (selectedGate != nil && snapshot.selectedGate == selectedGate) {
            selectionNotice.isHidden = true
            policyTable.isHidden = false
            addLauncher.isHidden = false
            policyTable.update(snapshot)
        }
        touchID.isEnabled = true
        touchID.state = snapshot.policy.requireTouchID ? .on : .off
        let events = snapshot.history ?? []
        submitting.formIntersection(snapshot.requests.map(\.id))
        let current = history.rootView
        if current.grants != snapshot.grants || current.events != events || current.pending != snapshot.requests || current.submitting != submitting || !current.actionsEnabled {
            history.rootView = GateHistoryView(events: events, grants: snapshot.grants, endGrant: { [weak self] id in
                guard let self else { return }
                self.peer()?.controlToolTemporary(id.uuidString, tool: self.tool, action: "end", reply: self.completion)
            }, pending: snapshot.requests, submitting: submitting) { [weak self] id, action in
                guard let self, self.history.rootView.actionsEnabled,
                      let request = self.state?.requests.first(where: { $0.id == id }) else { return }
                if action == "configure" { self.showEditor(for: request) }
                else { self.sendDecision(id, action: action, configuration: nil) }
            }
            // Replacing a pending row can leave the history height unchanged.
            if current.pending != snapshot.requests {
                history.enclosingScrollView?.documentView?.needsLayout = true
            }
        }
        for item in temporary.arrangedSubviews { temporary.removeArrangedSubview(item); item.removeFromSuperview() }
        guard !scoped || snapshot.selectedGate == selectedGate else { return }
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
    private func showEditor(for request: ApprovalSummary) {
        guard let state, let window = view.window, window.attachedSheet == nil else { return }
        guard let parents = request.configurableParents, !parents.isEmpty else { return }
        guard let policy = scoped ? state.requestPolicies[request.id] : state.policy else { return }
        editingRequest = request.id; editingRevision = policy.revision
        editor = GateEditor(policy: policy, tool: GatePolicyTool(rawValue: tool) ?? .ssh, parents: parents, hint: request.gatePolicyHint) { [weak self] edit in
            guard let self, let data = try? JSONEncoder().encode(edit) else { return }
            self.editingRequest = nil; self.editingRevision = nil
            self.sendDecision(request.id, action: "configureAndAllow", configuration: data)
        }
        window.beginSheet(editor!.window)
    }
    @objc private func setTouchID() {
        guard let state else { return }
        peer()?.setApprovalTouchID(touchID.state == .on, revision: (state.authenticationRevision ?? state.policy.revision).uuidString, reply: completion)
    }
    private func sendDecision(_ id: UUID, action: String, configuration: Data?) {
        guard history.rootView.actionsEnabled, let service = peer(), submitting.insert(id).inserted else { return }
        history.rootView.submitting = submitting
        service.decideToolApproval(id.uuidString, tool: tool, action: action, configuration: configuration) { [weak self] failure in
            Task { @MainActor in
                guard let self else { return }
                if let failure { self.submitting.remove(id); self.showFailure(failure) }
                self.refresh()
            }
        }
    }
}
