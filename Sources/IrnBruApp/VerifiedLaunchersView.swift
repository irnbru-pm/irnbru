import AppKit
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI

@MainActor final class VerifiedLaunchersView: NSObject {
    let view = NSStackView()
    private let list = NSStackView()
    private let choose = NSButton(title: "Add Launcher…", target: nil, action: nil)
    private let status = SetupStatusField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    private var snapshot: LauncherSettingsSnapshot?
    private var rows: [String: LauncherSettingsRow] = [:]
    private var scan: Task<Void, Never>?
    private var generation = UUID()
    private var loading = false
    private var saving = false

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        for stack in [view, list] {
            stack.orientation = .vertical; stack.alignment = .leading
        }
        list.spacing = 0; view.spacing = 12
        choose.target = self; choose.action = #selector(addLauncher)
        view.addArrangedSubview(choose); view.addArrangedSubview(list); view.addArrangedSubview(status)
        list.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        invalidate()
    }

    func invalidate() {
        generation = UUID(); scan?.cancel(); loading = false; saving = false; snapshot = nil
        for row in rows.values { row.removeFromSuperview() }
        rows.removeAll(); choose.isEnabled = false
        message("Connect to the menu helper to manage launchers.")
    }

    private func message(_ text: String) {
        status.stringValue = text; status.isHidden = text.isEmpty
    }

    func refresh() {
        guard view.window != nil, !loading, !saving, let peer = peer() else { return }
        loading = true
        let id = generation
        peer.launcherSettings { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.loading = false
                guard let data, let next = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                    self.message(error ?? "Launcher settings unavailable."); return
                }
                self.present(next)
            }
        }
    }

    func present(_ next: LauncherSettingsSnapshot) {
        let previous = snapshot
        snapshot = next; choose.isEnabled = true
        let ids = Set(next.known.keys).union(next.settings.launchers.keys)
        for (id, row) in rows where !ids.contains(id) && !row.hasEdits {
            row.removeFromSuperview(); rows[id] = nil
        }
        for id in ids {
            let prefs = next.settings.launchers[id] ?? LauncherPreferences(name: next.known[id] ?? id, path: "")
            if rows[id] == nil || previous?.settings.launchers[id] != next.settings.launchers[id]
                || previous?.legacyDetached.contains(id) != next.legacyDetached.contains(id)
                || previous?.legacyLibraries?.contains(id) != next.legacyLibraries?.contains(id)
                || previous?.observedPaths?[id] != next.observedPaths?[id] {
                install(id, prefs)
            }
        }
        for row in rows.values { row.isEditable = true }
        if previous == nil || rows.isEmpty { message(rows.isEmpty ? "Add an application or executable to configure its launcher settings." : "") }
    }

    @discardableResult private func install(_ id: String, _ prefs: LauncherPreferences) -> LauncherSettingsRow {
        rows[id]?.removeFromSuperview()
        let row = LauncherSettingsRow(id: id, preferences: prefs, legacy: snapshot?.legacyDetached.contains(id) == true,
                                      legacyLibraries: snapshot?.legacyLibraries?.contains(id) == true, observedPath: snapshot?.observedPaths?[id])
        row.inspect = { [weak self] url in
            if let url { self?.inspect(url, expecting: id) } else { self?.chooseFile(expecting: id) }
        }
        row.commit = { [weak self] draft in self?.save(id, draft: draft) }
        rows[id] = row
        let sorted = rows.keys.sorted { (rows[$0]!.name, $0) < (rows[$1]!.name, $1) }
        list.insertArrangedSubview(row, at: sorted.firstIndex(of: id)!)
        row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        return row
    }

    @objc private func addLauncher() { chooseFile(expecting: nil) }

    private func chooseFile(expecting id: String?) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel(); panel.prompt = "Review Launcher"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.inspect(url, expecting: id) }
        }
    }

    private func inspect(_ url: URL, expecting id: String?) {
        scan?.cancel()
        message("Checking signed executables in \(url.lastPathComponent)…")
        scan = Task {
            do {
                let result = try await LauncherScan.inspect(url)
                try Task.checkCancellation()
                guard id == nil || result.requirement == id else { throw AuthorizationFailure("The launcher’s signing identity changed.") }
                let key = result.requirement
                let row = rows[key] ?? install(key, LauncherPreferences(name: result.preferences.name, path: ""))
                row.show(result.preferences)
                row.scrollToVisible(row.bounds)
                message("")
            } catch {
                if !Task.isCancelled { message(error.localizedDescription) }
            }
        }
    }

    private func save(_ id: String, draft: LauncherPreferences) {
        guard !saving, var next = snapshot?.settings, let peer = peer() else { return }
        next.launchers[id] = draft
        guard let data = try? JSONEncoder().encode(next) else { return }
        saving = true; loading = false; generation = UUID()
        let token = generation
        choose.isEnabled = false; scan?.cancel()
        for row in rows.values { row.isEditable = false }
        message("Saving…")
        peer.setLauncherSettings(data) { [weak self] error in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                self.saving = false
                self.message(error ?? "")
                self.refresh()
            }
        }
    }
}

@MainActor private final class LauncherSettingsRow: NSView {
    private let baseline: LauncherPreferences
    private var draft: LauncherPreferences
    private var candidates: [String: String]?
    private var appURL: URL?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let identity = NSTextField(wrappingLabelWithString: "")
    private let libraries = NSButton(checkboxWithTitle: "Allow with library validation disabled", target: nil, action: nil)
    private let libraryNote = NSTextField(wrappingLabelWithString: "Third-party plug-ins loaded by this launcher can use its gate permissions.")
    private let details = NSStackView()
    private let helperList = NSStackView()
    private let disclosure = NSButton()
    private let detached = NSButton(checkboxWithTitle: "Allow detached processes", target: nil, action: nil)
    private let save = NSButton(title: "Save Changes", target: nil, action: nil)
    var inspect: ((URL?) -> Void)?
    var commit: ((LauncherPreferences) -> Void)?
    var isEditable = true {
        didSet {
            for control in [disclosure, detached, libraries, save] + helperList.arrangedSubviews.compactMap({ ($0 as? NSStackView)?.arrangedSubviews.first as? NSButton }) {
                control.isEnabled = isEditable
            }
        }
    }
    var hasEdits: Bool { draft != baseline }
    var name: String { draft.name }

    init(id: String, preferences: LauncherPreferences, legacy: Bool, legacyLibraries: Bool, observedPath: String?) {
        baseline = preferences; draft = preferences
        let bundleID = launcherBundleIdentifier(id)
        if let path = preferences.path.isEmpty ? observedPath : preferences.path {
            appURL = URL(fileURLWithPath: path)
        } else {
            appURL = bundleID.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        }
        super.init(frame: .zero)
        if let appURL, FileManager.default.fileExists(atPath: appURL.path) { icon.image = NSWorkspace.shared.icon(forFile: appURL.path) }
        else { icon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) }
        icon.imageScaling = .scaleProportionallyUpOrDown; icon.setAccessibilityElement(false)
        title.stringValue = preferences.name == id ? appURL?.deletingPathExtension().lastPathComponent ?? bundleID ?? name : name
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail; title.toolTip = id
        identity.stringValue = appURL?.path ?? "Path unavailable"
        identity.font = .systemFont(ofSize: NSFont.smallSystemFontSize); identity.textColor = .secondaryLabelColor
        identity.isSelectable = true; identity.lineBreakMode = .byCharWrapping; identity.toolTip = id
        details.orientation = .vertical; details.alignment = .leading; details.spacing = 5
        helperList.orientation = .vertical; helperList.alignment = .leading; helperList.spacing = 5
        disclosure.isBordered = false; disclosure.imagePosition = .imageLeading
        disclosure.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        disclosure.contentTintColor = .secondaryLabelColor; disclosure.target = self; disclosure.action = #selector(toggleHelpers)
        detached.allowsMixedState = legacy && draft.detached == nil
        detached.state = detached.allowsMixedState ? .mixed : draft.detached == true ? .on : .off
        detached.toolTip = "Requires a previously verified launch chain. SSH always requires a live launcher."
        detached.target = self; detached.action = #selector(editDetached)
        libraries.allowsMixedState = legacyLibraries && draft.allowLibraryValidationDisabled == nil
        libraries.state = libraries.allowsMixedState ? .mixed : draft.allowLibraryValidationDisabled == true ? .on : .off
        libraries.target = self; libraries.action = #selector(editLibraries)
        libraries.toolTip = libraryNote.stringValue
        libraryNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize); libraryNote.textColor = .secondaryLabelColor
        save.target = self; save.action = #selector(apply)
        let header = NSStackView(views: [title, NSView(), detached])
        header.alignment = .firstBaseline
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detached.setContentHuggingPriority(.required, for: .horizontal)
        for item in [header, identity, libraries, libraryNote, disclosure, helperList, save] { details.addArrangedSubview(item) }
        details.setCustomSpacing(9, after: identity)
        let line = NSBox(); line.boxType = .separator
        for child in [icon, details, line] { child.translatesAutoresizingMaskIntoConstraints = false; addSubview(child) }
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: topAnchor), line.leadingAnchor.constraint(equalTo: leadingAnchor), line.trailingAnchor.constraint(equalTo: trailingAnchor),
            icon.topAnchor.constraint(equalTo: topAnchor, constant: 16), icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            icon.widthAnchor.constraint(equalToConstant: 48), icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            details.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 16), details.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            details.topAnchor.constraint(equalTo: icon.topAnchor), details.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16),
            header.widthAnchor.constraint(equalTo: details.widthAnchor), identity.widthAnchor.constraint(equalTo: details.widthAnchor),
            libraryNote.widthAnchor.constraint(equalTo: details.widthAnchor),
            helperList.widthAnchor.constraint(equalTo: details.widthAnchor)
        ])
        helperList.isHidden = true; updateControls()
    }
    required init?(coder: NSCoder) { nil }

    func show(_ scanned: LauncherPreferences) {
        draft.name = scanned.name; draft.path = scanned.path
        let url = URL(fileURLWithPath: scanned.path)
        appURL = url
        icon.image = NSWorkspace.shared.icon(forFile: scanned.path)
        title.stringValue = scanned.name
        identity.stringValue = scanned.path
        identity.toolTip = scanned.path
        candidates = scanned.helpers
        helperList.isHidden = false; renderHelpers(); updateControls()
    }

    @objc private func toggleHelpers() {
        if !helperList.isHidden { helperList.isHidden = true }
        else {
            helperList.isHidden = false; renderHelpers()
            if candidates == nil {
                let url = draft.path.isEmpty ? appURL : URL(fileURLWithPath: draft.path)
                inspect?(url)
            }
        }
        updateControls()
    }

    private func renderHelpers() {
        for child in helperList.arrangedSubviews { child.removeFromSuperview() }
        let paths = Set((candidates ?? [:]).keys).union(draft.helpers.keys)
        for path in paths.sorted() {
            let fullPath = appURL?.appendingPathComponent(path).path ?? path
            let box = NSButton(checkboxWithTitle: "", target: self, action: #selector(editHelper(_:)))
            box.identifier = .init(path); box.setAccessibilityLabel(fullPath); box.toolTip = fullPath
            box.state = draft.helpers[path] != nil && (candidates?[path] == nil || candidates?[path] == draft.helpers[path]) ? .on : .off
            let label = NSTextField(wrappingLabelWithString: fullPath)
            label.lineBreakMode = .byCharWrapping; label.isSelectable = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let row = NSStackView(views: [box, label]); row.alignment = .firstBaseline; row.spacing = 4
            helperList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: helperList.widthAnchor).isActive = true
        }
        if paths.isEmpty, candidates != nil {
            helperList.addArrangedSubview(NSTextField(labelWithString: "No eligible nested helpers found."))
        }
    }

    private func updateControls() {
        disclosure.title = "Nested helpers (\(draft.helpers.count))"
        disclosure.image = NSImage(systemSymbolName: helperList.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        libraryNote.isHidden = libraries.state == .off
        save.isHidden = !hasEdits
    }

    @objc private func editHelper(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        draft.helpers[path] = sender.state == .on ? candidates?[path] ?? baseline.helpers[path] : nil
        updateControls()
    }
    @objc private func editLibraries() {
        libraries.allowsMixedState = false
        draft.allowLibraryValidationDisabled = libraries.state == .on
        updateControls()
    }
    @objc private func editDetached() {
        detached.allowsMixedState = false; draft.detached = detached.state == .on
        updateControls()
    }
    @objc private func apply() { commit?(draft) }
}
