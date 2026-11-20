import AppKit
import IrnBruAuthorization
import IrnBruCore

@MainActor final class VerifiedLaunchersView: NSObject {
    let view = NSStackView()
    private let picker = NSPopUpButton()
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
        picker.lineBreakMode = .byTruncatingTail
        picker.setAccessibilityLabel("Verified Launcher")
        picker.target = self; picker.action = #selector(selectKnown)
        choose.target = self; choose.action = #selector(chooseLauncher)
        save.target = self; save.action = #selector(commit)
        detached.target = self; detached.action = #selector(editDetached)
        view.addArrangedSubview(NSStackView(views: [picker, choose]))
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
        picker.removeAllItems(); picker.isEnabled = false; choose.isEnabled = false; detail.isHidden = true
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
                let changed = self.snapshot == nil || self.snapshot?.settings != next.settings
                self.snapshot = next
                self.choose.isEnabled = true
                self.updatePicker()
                if changed || self.selected == nil { self.selectKnown() }
            }
        }
    }

    private func updatePicker() {
        guard let snapshot else { return }
        var names = snapshot.known
        for (key, preferences) in snapshot.settings.launchers { names[key] = preferences.name }
        if let selected, let draft { names[selected] = draft.name }
        picker.removeAllItems()
        for (id, name) in names.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
            let item = NSMenuItem(title: name, action: nil, keyEquivalent: "")
            item.representedObject = id; item.toolTip = id; picker.menu?.addItem(item)
            if selected == id { picker.select(item) }
        }
        picker.isEnabled = !names.isEmpty
    }

    @objc private func selectKnown() {
        scan?.cancel()
        guard let snapshot, let key = picker.selectedItem?.representedObject as? String else {
            detail.isHidden = true; status.stringValue = "Choose a launcher to configure its helpers and detached processes."; return
        }
        selected = key
        draft = snapshot.settings.launchers[key] ?? LauncherPreferences(name: picker.titleOfSelectedItem ?? key, path: "")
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
                updatePicker(); status.stringValue = ""; render()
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
            button.widthAnchor.constraint(lessThanOrEqualTo: helpers.widthAnchor).isActive = true
            button.toolTip = path
            button.state = draft.helpers[path] != nil && (candidates[path] == nil || candidates[path] == draft.helpers[path]) ? .on : .off
            helpers.addArrangedSubview(button)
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
        detail.isHidden = true; choose.isEnabled = false; picker.isEnabled = false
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
