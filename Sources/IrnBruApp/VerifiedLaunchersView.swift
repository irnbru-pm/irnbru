import AppKit
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI

@MainActor final class VerifiedLaunchersView: NSObject {
    let view = NSStackView()
    private let list = NSStackView()
    private let choose = NSMenuToolbarItem(itemIdentifier: .init("AddVerifiedLauncher"))
    private let reload = NSToolbarItem(itemIdentifier: .init("RefreshVerifiedLaunchers"))
    private let save = NSToolbarItem(itemIdentifier: .init("SaveVerifiedLaunchers"))
    var toolbarItems: [NSToolbarItem] { [reload, choose, save] }
    private let status = SetupStatusField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    private var snapshot: LauncherSettingsSnapshot?
    private var rows: [String: LauncherSettingsRow] = [:]
    private var scan: Task<Void, Never>?
    private var generation = UUID()
    private var rescanRequested = false
    private var loading = false
    private var saving = false

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        for stack in [view, list] {
            stack.orientation = .vertical; stack.alignment = .leading
        }
        list.spacing = 0; view.spacing = 12
        for (item, title, symbol) in [(choose as NSToolbarItem, "Add Launcher", "plus"), (reload, "Refresh Launchers", "arrow.clockwise")] {
            item.label = title; item.toolTip = title; item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            item.autovalidates = false
        }
        save.title = "Save Changes"; save.label = save.title; save.isBordered = true
        save.autovalidates = false; save.target = self; save.action = #selector(saveChanges)
        reload.target = self; reload.action = #selector(refreshLaunchers)
        choose.showsIndicator = false
        Self.fillMenu(choose.menu, target: self, action: #selector(selectPreset(_:)), snapshot: nil)
        let overview = NSTextField(wrappingLabelWithString: "IrnBru verifies launchers by code signature. You can also select a root-protected executable installed under /opt/bru. Use + to add one or start with a preconfigured profile for ChatGPT, Claude, Claude Code, or herdr.")
        let guidance = NSTextField(wrappingLabelWithString: "Select the helpers that should share the parent’s policies. For a helper that needs different permissions, leave it unselected here and add its executable as a separate launcher with its own gate rules.\n\nTo remove a launcher, remove it from the gates and assignments listed in its row. It disappears from this list when you remove the last reference.")
        overview.textColor = .secondaryLabelColor
        guidance.textColor = .secondaryLabelColor
        guidance.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        let introduction = NSGridView(views: [[overview, guidance]])
        introduction.columnSpacing = 24
        introduction.yPlacement = .top
        introduction.xPlacement = .fill
        view.addArrangedSubview(introduction)
        introduction.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        overview.widthAnchor.constraint(equalTo: guidance.widthAnchor).isActive = true
        view.addArrangedSubview(list); view.addArrangedSubview(status)
        list.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        invalidate()
    }

    func invalidate() {
        generation = UUID(); scan?.cancel(); rescanRequested = false; loading = false; saving = false; snapshot = nil
        for row in rows.values { row.removeFromSuperview() }
        rows.removeAll(); save.isEnabled = false; reload.isEnabled = false; choose.isEnabled = false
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
                if self.rescanRequested { self.rescanRequested = false; self.rescanRows() }
            }
        }
    }

    func present(_ next: LauncherSettingsSnapshot) {
        let previous = snapshot
        snapshot = next; reload.isEnabled = true; choose.isEnabled = true
        Self.fillMenu(choose.menu, target: self, action: #selector(selectPreset(_:)), snapshot: next)
        let ids = Set(next.launcherNames.keys.filter { !next.references(for: $0).isEmpty })
        for (id, row) in rows where !ids.contains(id) && (!row.hasEdits || previous?.references(for: id).isEmpty == false) {
            row.removeFromSuperview(); rows[id] = nil
        }
        for id in ids {
            let prefs = next.settings.launchers[id] ?? LauncherPreferences(name: next.known[id] ?? id, path: "")
            if rows[id] == nil || previous?.settings.launchers[id] != next.settings.launchers[id]
                || previous?.legacyDetached.contains(id) != next.legacyDetached.contains(id)
                || previous?.legacyLibraries?.contains(id) != next.legacyLibraries?.contains(id)
                || previous?.references(for: id) != next.references(for: id)
                || previous?.observedPaths?[id] != next.observedPaths?[id] {
                install(id, prefs)
            }
        }
        for row in rows.values { row.isEditable = true }
        updateSaveButton()
        if previous == nil || rows.isEmpty { message(rows.isEmpty ? "Add an application or executable to configure its launcher settings." : "") }
    }

    @discardableResult private func install(_ id: String, _ prefs: LauncherPreferences) -> LauncherSettingsRow {
        rows[id]?.removeFromSuperview()
        let references = snapshot?.references(for: id) ?? []
        var prefs = prefs
        if !references.isEmpty, snapshot?.settings.launchers[id] == nil { prefs.listedTools = [] }
        let row = LauncherSettingsRow(id: id, preferences: prefs, references: references, legacy: snapshot?.legacyDetached.contains(id) == true,
                                      legacyLibraries: snapshot?.legacyLibraries?.contains(id) == true, observedPath: snapshot?.observedPaths?[id])
        row.inspect = { [weak self] url in
            if let url { self?.inspect(url, expecting: id) } else { self?.chooseFile(expecting: id) }
        }
        row.didEdit = { [weak self] in self?.updateSaveButton() }
        rows[id] = row
        let sorted = rows.keys.sorted { (rows[$0]!.name, $0) < (rows[$1]!.name, $1) }
        list.insertArrangedSubview(row, at: sorted.firstIndex(of: id)!)
        row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        return row
    }

    @objc private func refreshLaunchers() {
        rescanRequested = true
        refresh()
    }

    private func rescanRows() {
        scan?.cancel()
        scan = Task {
            var errors: [String] = []
            for (id, row) in rows.sorted(by: { $0.key < $1.key }) {
                guard let url = row.rescanURL else { continue }
                do {
                    let result = try await LauncherScan.inspect(url)
                    try Task.checkCancellation()
                    guard result.requirement == id else { throw AuthorizationFailure("Signing identity changed.") }
                    if rows[id] === row { row.show(result.preferences, expand: false) }
                } catch {
                    if Task.isCancelled { return }
                    errors.append("\(row.name): \(error.localizedDescription)")
                }
            }
            message(errors.joined(separator: "\n"))
        }
    }

    static func fillMenu(_ menu: NSMenu, target: AnyObject, action: Selector, snapshot: LauncherSettingsSnapshot?) {
        menu.removeAllItems()
        let saved = snapshot.map { state in state.settings.launchers.filter { !state.references(for: $0.key).isEmpty } } ?? [:]
        let recent = UserDefaults.standard.stringArray(forKey: "recentVerifiedLauncherIDs") ?? []
        let ordered = recent.filter { saved[$0] != nil }
        func add(_ title: String, id: String? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = id
        }
        if !ordered.isEmpty {
            menu.addItem(.sectionHeader(title: "Recent Launchers"))
            for id in ordered { add(saved[id]!.name, id: id) }
            menu.addItem(.separator())
        }
        let others = saved.keys.filter { !ordered.contains($0) }.sorted { (saved[$0]!.name, $0) < (saved[$1]!.name, $1) }
        if !others.isEmpty {
            menu.addItem(.sectionHeader(title: "Verified Launchers"))
            for id in others { add(saved[id]!.name, id: id) }
            menu.addItem(.separator())
        }
        for title in ["ChatGPT", "Claude", "Claude Code", "herdr", "Choose Application or Executable…"] { add(title) }
    }

    static func remember(_ ids: [String]) {
        let defaults = UserDefaults.standard
        let old = defaults.stringArray(forKey: "recentVerifiedLauncherIDs") ?? []
        defaults.set(Array((ids + old.filter { !ids.contains($0) }).prefix(10)), forKey: "recentVerifiedLauncherIDs")
    }

    static func claudeCodeDownload(in directory: URL) throws -> URL {
        let files = FileManager.default
        func children(of folder: URL) throws -> [URL] {
            do {
                return try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            } catch CocoaError.fileReadNoSuchFile {
                return []
            }
        }
        let versions = try children(of: directory).filter {
            $0.lastPathComponent.wholeMatch(of: /[0-9]+\.[0-9]+\.[0-9]+/) != nil
        }.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
        for version in versions where version.hasDirectoryPath {
            for build in try children(of: version).sorted(by: { $0.path < $1.path }) where build.hasDirectoryPath {
                let app = build.appendingPathComponent("claude.app")
                if files.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/claude").path) { return app }
            }
        }
        throw AuthorizationFailure("Run Claude Code once in Claude to download it, then try again.")
    }

    static func presetURL(_ name: String) throws -> URL? {
        switch name {
        case "ChatGPT": return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.chat")
        case "Claude": return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.anthropic.claudefordesktop")
        case "Claude Code": return try claudeCodeDownload(in: URL.applicationSupportDirectory.appendingPathComponent("Claude/claude-code"))
        case "herdr": return ["/Applications/herdr.app", "/opt/bru/bin/herdr", "/opt/homebrew/bin/herdr", "/usr/local/bin/herdr"]
            .first(where: { FileManager.default.fileExists(atPath: $0) }).map { URL(fileURLWithPath: $0) }
        default: return nil
        }
    }

    @objc private func selectPreset(_ item: NSMenuItem) {
        if let id = item.representedObject as? String {
            if let row = rows[id] { row.scrollToVisible(row.bounds) }
        } else {
            do {
                if let url = try Self.presetURL(item.title) {
                    inspect(url, expecting: nil, preset: item.title)
                } else {
                    chooseFile(expecting: nil, preset: item.title)
                }
            } catch { message(error.localizedDescription) }
        }
    }

    private func chooseFile(expecting id: String?, preset: String? = nil) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel(); panel.prompt = "Review Launcher"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.inspect(url, expecting: id, preset: preset) }
        }
    }

    static func scanLauncher(_ url: URL, preset: String?) async throws -> LauncherScan {
        let result = try await LauncherScan.inspect(url)
        switch preset {
        case "ChatGPT":
            guard ["com.openai.chat", "com.openai.codex"].contains(result.preferences.parentSigner?.identifier ?? ""), result.preferences.parentSigner?.team == "2DC432GLL2" else { throw AuthorizationFailure("Choose the OpenAI-signed ChatGPT application.") }
        case "Claude":
            guard result.preferences.parentSigner?.identifier == "com.anthropic.claudefordesktop", result.preferences.parentSigner?.team == "Q6L2SF6YDW" else { throw AuthorizationFailure("Choose the Anthropic-signed Claude application.") }
        case "Claude Code":
            guard isClaudeCode(result.preferences.parentSigner) else { throw AuthorizationFailure("Choose the Anthropic-signed Claude Code application.") }
        case "herdr":
            guard result.preferences.name.lowercased() == "herdr" else { throw AuthorizationFailure("Choose the herdr executable or signed app.") }
        default: break
        }
        return result
    }

    static func isClaudeCode(_ signer: HelperSigner?) -> Bool {
        signer?.identifier == "com.anthropic.claude-code" && signer?.team == "Q6L2SF6YDW"
    }

    static func presetDefaults(_ preset: String?, from scanned: LauncherPreferences) -> LauncherPreferences {
        if preset == "ChatGPT" { return chatGPTDefaults(from: scanned) }
        var defaults = LauncherPreferences(name: scanned.name, path: scanned.path)
        defaults.parentSigner = scanned.parentSigner
        defaults.bundleIdentifier = scanned.bundleIdentifier
        if preset == "Claude Code" && isClaudeCode(scanned.parentSigner) {
            defaults.name = "Claude Code"
            defaults.allowLibraryValidationDisabled = true
        }
        return defaults
    }

    static func chatGPTDefaults(from scanned: LauncherPreferences) -> LauncherPreferences {
        var defaults = LauncherPreferences(name: scanned.name, path: scanned.path)
        defaults.parentSigner = scanned.parentSigner
        defaults.bundleIdentifier = scanned.bundleIdentifier
        defaults.allowLibraryValidationDisabled = true
        let selected = (scanned.helperSigners ?? [:]).filter { _, signer in
            guard signer.team == "2DC432GLL2" else { return false }
            return signer.identifier == "codex" || (signer.identifier == "com.openai.codex.helper"
                && signer.executableName == "Codex (Aperitif)")
        }
        defaults.helpers = scanned.helpers.filter { selected[$0.key] != nil }
        defaults.helperSigners = selected
        return defaults
    }

    private func inspect(_ url: URL, expecting id: String?, preset: String? = nil) {
        scan?.cancel()
        message("Checking launcher identity for \(url.lastPathComponent)…")
        scan = Task {
            do {
                let result = try await Self.scanLauncher(url, preset: preset)
                try Task.checkCancellation()
                guard id == nil || result.requirement == id else { throw AuthorizationFailure("The launcher’s identity changed.") }
                let key = result.requirement
                let preferences = snapshot?.settings.launchers[key] ?? LauncherPreferences(name: result.preferences.name, path: "")
                let row = rows[key] ?? install(key, preferences)
                row.show(result.preferences, preset: snapshot?.settings.launchers[key] == nil ? preset : nil)
                row.scrollToVisible(row.bounds)
                message("")
            } catch {
                if !Task.isCancelled { message(error.localizedDescription) }
            }
        }
    }

    var pendingSettings: LauncherSettings? {
        let edits = rows.filter { $0.value.hasEdits }
        guard var next = snapshot?.settings, !edits.isEmpty, edits.values.allSatisfy({ !$0.missingSigner }) else { return nil }
        for (id, row) in edits { next.launchers[id] = row.storageDraft }
        return next
    }

    private func updateSaveButton() {
        save.isEnabled = !saving && pendingSettings != nil
        save.toolTip = rows.values.contains { $0.hasEdits && $0.missingSigner }
            ? "Refresh the helper list or deselect helpers whose signing identity is unavailable."
            : "Save all launcher changes"
    }

    @objc private func saveChanges() {
        guard !saving, let next = pendingSettings, let peer = peer() else { return }
        guard let data = try? JSONEncoder().encode(next) else { return }
        let ids = rows.filter { $0.value.hasEdits }.keys.sorted()
        saving = true; loading = false; generation = UUID()
        let token = generation
        save.isEnabled = false; reload.isEnabled = false; choose.isEnabled = false; scan?.cancel()
        for row in rows.values { row.isEditable = false }
        message("Saving…")
        peer.setLauncherSettings(data) { [weak self] error in
            Task { @MainActor in
                guard let self, token == self.generation else { return }
                if error == nil { Self.remember(ids) }
                self.saving = false
                self.message(error ?? "")
                self.refresh()
            }
        }
    }
}

@MainActor private final class LauncherSettingsRow: NSView {
    private let baseline: LauncherPreferences
    private(set) var draft: LauncherPreferences
    private var scannedSigners: [String: HelperSigner] = [:]
    private let outsideNote = "An app bundle is the .app folder that contains the app and its helper programs. Turn this on to let a selected helper use the launcher’s gate permissions when it runs from another folder. IrnBru verifies the installed app and the helper’s signing identity, so copies and other versions with the same identity can qualify."
    private let outside = NSButton(checkboxWithTitle: "Allow helpers outside parent bundle", target: nil, action: nil)
    private let libraryInfo = NSButton()
    private let outsideInfo = NSButton()
    private static let packageTools = CredentialTool.allCases.filter { $0.packageName != nil }
    private let initialGate = NSPopUpButton()
    var rescanURL: URL? { appURL?.pathExtension == "app" ? appURL : nil }
    private var candidates: [String: String]?
    private var appURL: URL?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let identity = NSTextField(wrappingLabelWithString: "")
    private let libraries = NSButton(checkboxWithTitle: "Allow with library validation disabled", target: nil, action: nil)
    private let libraryNote = "Library validation is a macOS check that normally lets a process load only code signed by Apple or its own developer. Turn this on to let the launcher and its selected helpers qualify for gate permissions even when they disable that check. Third-party plug-ins they load can then use those permissions."
    private let details = NSStackView()
    private let helperList = NSStackView()
    private let disclosure = NSButton()
    private let detached = NSButton(checkboxWithTitle: "Allow detached processes", target: nil, action: nil)
    var inspect: ((URL?) -> Void)?
    var didEdit: (() -> Void)?
    var missingSigner: Bool {
        draft.allowOutsideBundle == true && (draft.parentSigner == nil || draft.selectedHelpers?.values.contains { $0.signer == nil } == true || draft.helpers.keys.contains { draft.helperSigners?[$0] == nil })
    }
    var isEditable = true {
        didSet {
            for control in [disclosure, detached, libraries, outside, initialGate] + helperList.arrangedSubviews.compactMap({ $0 as? NSButton ?? ($0 as? NSStackView)?.arrangedSubviews.first as? NSButton }) {
                control.isEnabled = isEditable
            }
        }
    }
    var storageDraft: LauncherPreferences { candidates == nil ? draft : draft.forStorage() }
    var hasEdits: Bool { storageDraft != baseline }
    var name: String { draft.name }

    init(id: String, preferences: LauncherPreferences, references: [String], legacy: Bool, legacyLibraries: Bool, observedPath: String?) {
        baseline = preferences; draft = preferences
        let bundleID = preferences.bundleIdentifier ?? launcherBundleIdentifier(id)
        if let path = preferences.path.isEmpty ? observedPath : preferences.path {
            appURL = URL(fileURLWithPath: path)
        } else {
            appURL = bundleID.flatMap { LauncherScan.installedApplication(bundleID: $0, matching: id) }
        }
        super.init(frame: .zero)
        if let appURL, FileManager.default.fileExists(atPath: appURL.path) { icon.image = NSWorkspace.shared.icon(forFile: appURL.path) }
        else { icon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) }
        icon.imageScaling = .scaleProportionallyUpOrDown; icon.setAccessibilityElement(false)
        title.stringValue = preferences.name == id ? appURL?.deletingPathExtension().lastPathComponent ?? bundleID ?? name : name
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail; title.toolTip = id
        identity.stringValue = appURL?.path ?? preferences.parentSigner?.identifier ?? "Path unavailable"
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
        libraries.toolTip = libraryNote
        let libraryControls = NSStackView(views: [libraries, libraryInfo])
        let header = NSStackView(views: [title, NSView(), detached])
        header.alignment = .firstBaseline
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detached.setContentHuggingPriority(.required, for: .horizontal)
        outside.target = self; outside.action = #selector(editOutside)
        outside.state = draft.allowOutsideBundle == true ? .on : .off
        for (button, description) in [(libraryInfo, "About disabled library validation"), (outsideInfo, "About helpers outside the parent bundle")] {
            button.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: description)
            button.isBordered = false; button.target = self; button.action = #selector(showInfo(_:))
        }
        let outsideControls = NSStackView(views: [outside, outsideInfo])
        initialGate.addItems(withTitles: Self.packageTools.map(\.title))
        if references.isEmpty { draft.listedTools = [Self.packageTools[initialGate.indexOfSelectedItem].rawValue] }
        initialGate.setAccessibilityLabel("Initial tool gate")
        initialGate.target = self; initialGate.action = #selector(changeGate)
        let gateRow = NSStackView(views: [NSTextField(labelWithString: "List in gate"), initialGate])
        gateRow.isHidden = !references.isEmpty
        let usage = NSTextField(wrappingLabelWithString: "Used by " + references.joined(separator: ", "))
        usage.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        usage.textColor = .secondaryLabelColor
        usage.isHidden = references.isEmpty
        for item in [header, identity, usage, gateRow, libraryControls, outsideControls, disclosure, helperList] { details.addArrangedSubview(item) }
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
            helperList.widthAnchor.constraint(equalTo: details.widthAnchor)
        ])
        helperList.isHidden = true; updateControls()
    }
    required init?(coder: NSCoder) { nil }

    @objc private func changeGate() {
        draft.listedTools = [Self.packageTools[initialGate.indexOfSelectedItem].rawValue]
        updateControls()
    }
    @objc private func editOutside() {
        draft.allowOutsideBundle = outside.state == .on
        if outside.state == .on, candidates == nil { inspect?(appURL) }
        updateControls()
    }
    @objc private func showInfo(_ sender: NSButton) {
        let label = NSTextField(wrappingLabelWithString: sender === libraryInfo ? libraryNote : outsideNote)
        let stack = NSStackView(views: [label]); stack.edgeInsets = .init(top: 12, left: 14, bottom: 12, right: 14)
        label.widthAnchor.constraint(equalToConstant: 280).isActive = true
        let controller = NSViewController(); controller.view = stack
        let popover = NSPopover(); popover.contentViewController = controller; popover.behavior = .transient
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxY)
    }

    func show(_ scanned: LauncherPreferences, expand: Bool = true, preset: String? = nil) {
        draft.name = VerifiedLaunchersView.isClaudeCode(scanned.parentSigner) ? "Claude Code" : scanned.name
        draft.path = scanned.path
        draft.bundleIdentifier = scanned.bundleIdentifier
        draft.parentSigner = scanned.parentSigner
        let url = URL(fileURLWithPath: scanned.path)
        appURL = url
        icon.image = NSWorkspace.shared.icon(forFile: scanned.path)
        title.stringValue = draft.name
        identity.stringValue = scanned.path
        identity.toolTip = scanned.path
        // Restore selections at their current scan locations, including unsaved edits.
        var selection = storageDraft.selectedHelpers ?? [:]
        draft.helpers = [:]
        draft.helperSigners = nil
        // A vendor can ship multiple copies of the same executable identity.
        // Present one checkbox for the permission they share.
        var seen = Set<String>()
        candidates = scanned.helpers.sorted { $0.key < $1.key }.reduce(into: [:]) { choices, item in
            if seen.insert(item.value).inserted { choices[item.key] = item.value }
        }
        for (location, key) in candidates ?? [:] where selection[key] != nil {
            draft.helpers[location] = key
            selection.removeValue(forKey: key)
        }
        draft.selectedHelpers = selection
        scannedSigners = scanned.helperSigners ?? [:]
        let defaults = VerifiedLaunchersView.presetDefaults(preset, from: scanned)
        if defaults.allowLibraryValidationDisabled == true {
            draft.allowLibraryValidationDisabled = defaults.allowLibraryValidationDisabled
            libraries.allowsMixedState = false
            libraries.state = .on
        }
        let recommendedKeys = Set(defaults.helpers.values)
        for (path, signer) in scannedSigners where candidates?[path] != nil {
            let recommended = preset == "Claude" && VerifiedLaunchersView.isClaudeCode(signer)
            if let key = scanned.helpers[path], recommended || recommendedKeys.contains(key) { draft.helpers[path] = key }
            if draft.helpers[path] == scanned.helpers[path] { rememberSigner(signer, path: path) }
        }
        if expand { helperList.isHidden = false }
        renderHelpers(); updateControls()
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
        for (key, helper) in (draft.selectedHelpers ?? [:]).sorted(by: { $0.value.name < $1.value.name }) {
            let box = NSButton(checkboxWithTitle: helper.name, target: self, action: #selector(editSavedHelper(_:)))
            box.state = .on
            box.identifier = .init(key)
            helperList.addArrangedSubview(box)
            if let signer = helper.signer { helperList.addArrangedSubview(helperDetail(signer.identifier)) }
        }
        let paths = Set((candidates ?? [:]).keys).union(draft.helpers.keys)
        if let team = draft.parentSigner?.team, !paths.isEmpty {
            helperList.addArrangedSubview(helperDetail("Team ID  \(team)"))
        }
        let groups = Dictionary(grouping: paths) { path in
            let parts = path.split(separator: "/").dropLast()
            return parts.indices.compactMap { i -> String? in
                let ext = (String(parts[i]) as NSString).pathExtension.lowercased()
                guard ["app", "framework", "xpc", "appex", "bundle"].contains(ext) else { return nil }
                return parts[...i].joined(separator: "/")
            }
        }
        var headings = Set<String>()
        for containers in groups.keys.sorted(by: { $0.lexicographicallyPrecedes($1) }) {
            for (depth, container) in containers.enumerated() where headings.insert(container).inserted {
                let title = NSTextField(labelWithString: (container as NSString).lastPathComponent)
                title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
                let icon = NSImageView(image: NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil) ?? NSImage())
                icon.setAccessibilityElement(false)
                let heading = NSStackView(views: [icon, title])
                heading.alignment = .centerY; heading.spacing = 6
                heading.edgeInsets = .init(top: 8, left: CGFloat(depth * 18), bottom: 2, right: 0)
                helperList.addArrangedSubview(heading)
            }
            let members = groups[containers, default: []].sorted {
                (($0 as NSString).lastPathComponent, $0) < (($1 as NSString).lastPathComponent, $1)
            }
            for path in members { addHelper(path, depth: containers.count) }
        }
        if paths.isEmpty, draft.selectedHelpers?.isEmpty != false, candidates != nil {
            helperList.addArrangedSubview(NSTextField(labelWithString: "No eligible nested helpers found."))
        }
    }

    private func helperDetail(_ value: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor; label.isSelectable = true; label.lineBreakMode = .byCharWrapping
        return label
    }

    private func addHelper(_ path: String, depth: Int) {
        let fullPath = appURL?.appendingPathComponent(path).path ?? path
        let box = NSButton(checkboxWithTitle: (path as NSString).lastPathComponent, target: self, action: #selector(editHelper(_:)))
        box.identifier = .init(path); box.setAccessibilityLabel(fullPath); box.toolTip = fullPath
        box.state = draft.helpers[path] != nil && (candidates?[path] == nil || candidates?[path] == draft.helpers[path]) ? .on : .off
        let signer = scannedSigners[path] ?? draft.helperSigners?[path]
        var metadata = signer?.identifier ?? launcherBundleIdentifier(draft.helpers[path] ?? "") ?? "Signing ID unavailable"
        if signer?.team == nil { metadata += signer == nil ? "  ·  Team ID unavailable" : "  ·  No Team ID" }
        else if let team = signer?.team, team != draft.parentSigner?.team { metadata += "  ·  Team ID  \(team)" }
        let signing = helperDetail(metadata), location = helperDetail(fullPath)
        let row = NSStackView(views: [box, signing, location])
        let inset = CGFloat(depth * 18)
        row.orientation = .vertical; row.alignment = .leading; row.spacing = 3
        row.edgeInsets = .init(top: 2, left: inset, bottom: 5, right: 0)
        helperList.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: helperList.widthAnchor).isActive = true
        for field in [signing, location] {
            field.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -inset).isActive = true
        }
    }

    private func updateControls() {
        disclosure.title = "Nested helpers (\(draft.helpers.count + (draft.selectedHelpers?.count ?? 0)))"
        disclosure.image = NSImage(systemSymbolName: helperList.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        let pathOnly = draft.parentSigner == nil && draft.path.hasPrefix("/opt/bru/") && appURL?.pathExtension != "app"
        libraries.superview?.isHidden = pathOnly
        disclosure.isHidden = pathOnly
        if pathOnly { helperList.isHidden = true }
        outside.superview?.isHidden = appURL?.pathExtension != "app"
        didEdit?()
    }

    private func rememberSigner(_ signer: HelperSigner, path: String) {
        if draft.helperSigners == nil { draft.helperSigners = [:] }
        draft.helperSigners?[path] = signer
    }

    @objc private func editSavedHelper(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        draft.selectedHelpers?[key] = sender.state == .on ? baseline.selectedHelpers?[key] : nil
        updateControls()
    }

    @objc private func editHelper(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue else { return }
        draft.helpers[path] = sender.state == .on ? candidates?[path] ?? baseline.helpers[path] : nil
        if sender.state == .on, let signer = scannedSigners[path] { rememberSigner(signer, path: path) }
        else { draft.helperSigners?[path] = nil }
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
}
