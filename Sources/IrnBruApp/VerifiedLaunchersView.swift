import AppKit
import IrnBruAuthorization
import IrnBruCore

@MainActor final class VerifiedLaunchersView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var rows: [(key: String, value: String)] = []
    private lazy var tableHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
    private var updatingRows = false
    private let choose = NSButton(title: "Choose Application or Executable…", target: nil, action: nil)
    private let detached = NSButton(checkboxWithTitle: "Allow detached processes with retained provenance", target: nil, action: nil)
    private let helpers = NSStackView()
    private let save = NSButton(title: "Save Changes", target: nil, action: nil)
    private let status = SetupStatusField(wrappingLabelWithString: "")
    private let detail = NSStackView()
    private let peer: () -> EngineService?
    private var snapshot: LauncherSettingsSnapshot?
    private var selected: String?
    private var draft: LauncherPreferences?
    private var candidates: [String: String] = [:]
    private var scan: Task<Void, Never>?
    private var generation = UUID()
    private var loading = false
    private var saving = false

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        for stack in [view, detail, helpers] {
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        }
        table.setAccessibilityLabel("Verified Launchers")
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsEmptySelection = false
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        for (title, width) in [("Launcher", 240.0), ("Helpers", 75.0), ("Detached processes", 150.0)] {
            let column = NSTableColumn(identifier: .init(title))
            column.title = title; column.width = width
            table.addTableColumn(column)
        }
        table.dataSource = self; table.delegate = self
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        choose.target = self; choose.action = #selector(chooseLauncher)
        save.target = self; save.action = #selector(commit)
        detached.target = self; detached.action = #selector(editDetached)
        view.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        tableHeight.isActive = true
        view.addArrangedSubview(choose)
        detail.addArrangedSubview(detached)
        detail.addArrangedSubview(NSTextField(wrappingLabelWithString: "IrnBru must have previously verified the process’s launch chain. SSH always requires a live launcher."))
        detail.addArrangedSubview(ToolLayout.section("Nested helpers", [helpers]))
        detail.addArrangedSubview(save)
        view.addArrangedSubview(detail); view.addArrangedSubview(status)
        invalidate()
    }

    func invalidate() {
        generation = UUID(); scan?.cancel(); loading = false; saving = false
        snapshot = nil; selected = nil; draft = nil
        rows = []; table.reloadData(); scroll.isHidden = true; table.isEnabled = false; choose.isEnabled = false; detail.isHidden = true
        status.stringValue = "Connect to the menu helper to manage launchers."
    }

    func refresh() {
        guard view.superview != nil, view.window != nil, !loading, !saving, let peer = peer() else { return }
        loading = true
        let id = generation
        peer.launcherSettings { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.loading = false
                guard let data, let next = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                    self.status.reportError(error ?? "Launcher settings unavailable."); return
                }
                self.present(next)
            }
        }
    }

    func present(_ next: LauncherSettingsSnapshot) {
        let changed = snapshot?.settings != next.settings
        snapshot = next
        choose.isEnabled = true
        updateRows()
        if changed || selected == nil { selectKnown() }
    }

    private func updateRows() {
        guard let snapshot else { return }
        var names = snapshot.known
        for (key, preferences) in snapshot.settings.launchers { names[key] = preferences.name }
        if let selected, let draft { names[selected] = draft.name }
        updatingRows = true
        defer { updatingRows = false }
        rows = names.sorted { ($0.value, $0.key) < ($1.value, $1.key) }
        table.reloadData()
        let header = table.headerView?.frame.height ?? 0
        tableHeight.constant = header + CGFloat(min(rows.count, 8)) * (table.rowHeight + table.intercellSpacing.height) + 2
        scroll.isHidden = rows.isEmpty
        table.isEnabled = !rows.isEmpty
        if !rows.isEmpty {
            let index = rows.firstIndex { $0.key == selected } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let (id, name) = rows[row]
        let preferences = snapshot?.settings.launchers[id]
        let text: String
        switch tableColumn?.identifier.rawValue {
        case "Launcher": text = name
        case "Helpers": text = String(preferences?.helpers.count ?? 0)
        case "Detached processes":
            if let allowed = preferences?.detached { text = allowed ? "Allowed" : "Off" }
            else { text = snapshot?.legacyDetached.contains(id) == true ? "Varies by gate" : "Off" }
        default: return nil
        }
        let field = NSTextField(labelWithString: text)
        field.lineBreakMode = .byTruncatingTail
        if tableColumn === table.tableColumns.first { field.toolTip = id }
        return field
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !updatingRows, table.selectedRow >= 0 else { return }
        selectKnown()
    }

    private func selectKnown() {
        scan?.cancel()
        guard let snapshot, rows.indices.contains(table.selectedRow) else {
            detail.isHidden = true; status.stringValue = "Choose a launcher to configure its helpers and detached processes."; return
        }
        let (key, name) = rows[table.selectedRow]
        selected = key
        draft = snapshot.settings.launchers[key] ?? LauncherPreferences(name: name, path: "")
        candidates = draft?.helpers ?? [:]
        status.stringValue = ""
        render()
        if let path = draft?.path, path.hasSuffix(".app") { inspect(URL(fileURLWithPath: path), expecting: key) }
    }

    @objc private func chooseLauncher() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.prompt = "Review Launcher"; panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.inspect(url, expecting: nil) }
        }
    }

    private func inspect(_ url: URL, expecting: String?) {
        scan?.cancel()
        detail.isHidden = true
        status.stringValue = "Checking signed executables in \(url.lastPathComponent)…"
        scan = Task {
            do {
                let result = try await LauncherScan.inspect(url)
                try Task.checkCancellation()
                guard let snapshot, expecting == nil || result.requirement == expecting else {
                    throw AuthorizationFailure("The launcher’s signing identity changed.")
                }
                selected = result.requirement
                var next = result.preferences
                candidates = next.helpers
                next.helpers = snapshot.settings.launchers[result.requirement]?.helpers ?? [:]
                next.detached = snapshot.settings.launchers[result.requirement]?.detached
                draft = next
                updateRows(); status.stringValue = ""; render()
            } catch {
                guard !Task.isCancelled else { return }
                render(); status.reportError(error.localizedDescription)
            }
        }
    }

    private func render() {
        guard let draft, let selected else { detail.isHidden = true; return }
        detail.isHidden = false; save.isEnabled = true
        let legacy = draft.detached == nil && snapshot?.legacyDetached.contains(selected) == true
        detached.allowsMixedState = legacy
        detached.state = legacy ? .mixed : draft.detached == true ? .on : .off
        detached.toolTip = legacy ? "Some gates previously allowed detached processes. Choose a setting to apply to every eligible gate." : nil
        for child in helpers.arrangedSubviews { child.removeFromSuperview() }
        let paths = Set(candidates.keys).union(draft.helpers.keys)
        if paths.isEmpty {
            helpers.addArrangedSubview(NSTextField(wrappingLabelWithString: draft.path.isEmpty ? "Choose the application to see its signed helpers." : "No eligible nested helpers found."))
        }
        for path in paths.sorted() {
            let button = NSButton(checkboxWithTitle: path, target: self, action: #selector(editHelper(_:)))
            button.identifier = NSUserInterfaceItemIdentifier(path)
            button.lineBreakMode = .byTruncatingMiddle
            button.toolTip = path
            button.state = draft.helpers[path] != nil && (candidates[path] == nil || candidates[path] == draft.helpers[path]) ? .on : .off
            helpers.addArrangedSubview(button)
            button.widthAnchor.constraint(lessThanOrEqualTo: helpers.widthAnchor).isActive = true
        }
    }

    @objc private func editDetached() {
        detached.allowsMixedState = false
        draft?.detached = detached.state == .on
    }
    @objc private func editHelper(_ button: NSButton) {
        guard let path = button.identifier?.rawValue else { return }
        draft?.helpers[path] = button.state == .on ? candidates[path] : nil
    }

    @objc private func commit() {
        guard !saving, let selected, let draft, var next = snapshot?.settings, let peer = peer() else { return }
        next.launchers[selected] = draft
        guard let data = try? JSONEncoder().encode(next) else { return }
        saving = true; loading = false; generation = UUID()
        let id = generation
        detail.isHidden = true; choose.isEnabled = false; table.isEnabled = false
        status.stringValue = "Saving…"
        peer.setLauncherSettings(data) { [weak self] error in
            Task { @MainActor in
                guard let self, id == self.generation else { return }
                self.saving = false
                if let error { self.render(); self.status.reportError(error) }
                else { self.status.stringValue = "Changes saved." }
                self.refresh()
            }
        }
    }
}
