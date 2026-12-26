import AppKit
import SwiftUI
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
    private var pendingReveal: String?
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
        updateToolbarMenu(nil)
        let overview = NSTextField(wrappingLabelWithString: "IrnBru verifies launchers by code signature. You can also select a root-protected executable installed under /opt/bru. Use + to choose a preset or add an application or executable.")
        let guidance = NSTextField(wrappingLabelWithString: "Add a helper to share its parent’s policies. To give it separate gate rules, add its executable as a launcher instead.\n\nTo remove a launcher, remove it from the gates and assignments listed in its row. Review allowed intermediaries here. Scripts run through them can use the launcher’s permissions across projects.")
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
        pendingReveal = nil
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
        updateToolbarMenu(next)
        let ids = Set(next.launcherNames.keys.filter { next.isListed($0) })
        for (id, row) in rows where !ids.contains(id) && (!row.hasEdits || previous?.isListed(id) == true) {
            row.removeFromSuperview(); rows[id] = nil
        }
        for id in ids {
            let prefs = next.settings.launchers[id] ?? LauncherPreferences(name: next.known[id] ?? id, path: "")
            if rows[id] == nil || previous?.settings.launchers[id] != next.settings.launchers[id]
                || previous?.legacyDetached.contains(id) != next.legacyDetached.contains(id)
                || previous?.references(for: id) != next.references(for: id)
                || previous?.observedPaths?[id] != next.observedPaths?[id] {
                install(id, prefs)
            }
        }
        for row in rows.values { row.isEditable = true }
        updateSaveButton()
        if previous == nil || rows.isEmpty { message(rows.isEmpty ? "Add an application or executable to configure its launcher settings." : "") }
        if let id = pendingReveal {
            pendingReveal = nil
            if view.window != nil {
                if let row = rows[id] { row.reveal() }
                else { message("This launcher is no longer listed.") }
            }
        }
    }

    func reveal(_ id: String) {
        pendingReveal = nil
        if let row = rows[id] { row.reveal() }
        else { pendingReveal = id }
    }

    @discardableResult private func install(_ id: String, _ prefs: LauncherPreferences) -> LauncherSettingsRow {
        rows[id]?.removeFromSuperview()
        let references = snapshot?.references(for: id) ?? []
        var prefs = prefs
        if !references.isEmpty, snapshot?.settings.launchers[id] == nil { prefs.listedTools = [] }
        let row = LauncherSettingsRow(id: id, preferences: prefs, references: references, legacy: snapshot?.legacyDetached.contains(id) == true,
                                      observedPath: snapshot?.observedPaths?[id])
        row.inspect = { [weak self] url in
            if let url { self?.inspect(url, expecting: id, pickHelper: true) } else { self?.chooseFile(expecting: id, pickHelper: true) }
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
                    if rows[id] === row { row.show(result.preferences) }
                } catch {
                    if Task.isCancelled { return }
                    errors.append("\(row.name): \(error.localizedDescription)")
                }
            }
            message(errors.joined(separator: "\n"))
        }
    }

    private func updateToolbarMenu(_ snapshot: LauncherSettingsSnapshot?) {
        Self.fillMenu(choose.menu, target: self, action: #selector(selectPreset(_:)), snapshot: snapshot)
        // The toolbar pull-down uses its first item as the button title.
        choose.menu.insertItem(withTitle: choose.label, action: nil, keyEquivalent: "", at: 0).isHidden = true
    }

    struct Preset {
        let name: String
    }

    static func fillMenu(_ menu: NSMenu, target: AnyObject, action: Selector, snapshot: LauncherSettingsSnapshot?) {
        menu.removeAllItems()
        let saved = snapshot.map { state in state.settings.launchers.filter { state.isListed($0.key) } } ?? [:]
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
        for (name, title) in [("ChatGPT", "ChatGPT / Codex"), ("Claude", "Claude / Claude Code"),
                              ("Claude Code", "Claude Code Only"), ("herdr", "herdr"), ("Rex", "Rex")] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = Preset(name: name)
        }
        add("Choose Application or Executable…")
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
        case "Rex": return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.superlogical.rex")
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
                let preset = (item.representedObject as? Preset)?.name
                if let preset, let url = try Self.presetURL(preset) {
                    inspect(url, expecting: nil, preset: preset)
                } else {
                    chooseFile(expecting: nil, preset: preset)
                }
            } catch { message(error.localizedDescription) }
        }
    }

    private func chooseFile(expecting id: String?, preset: String? = nil, pickHelper: Bool = false) {
        guard let window = view.window else { return }
        let panel = NSOpenPanel(); panel.prompt = "Review Launcher"
        panel.beginSheetModal(for: window) { [weak self] result in
            if result == .OK, let url = panel.url { self?.inspect(url, expecting: id, preset: preset, pickHelper: pickHelper) }
        }
    }

    static func scanLauncher(_ url: URL, preset: String?) async throws -> LauncherScan {
        let result = try await LauncherScan.inspect(url)
        switch preset {
        case "ChatGPT":
            guard result.preferences.isChatGPT else { throw AuthorizationFailure("Choose the OpenAI-signed ChatGPT application.") }
        case "Rex":
            guard isRex(result.preferences) else { throw AuthorizationFailure("Choose the signed Rex application.") }
        case "Claude":
            guard isClaudeDesktop(result.preferences) else { throw AuthorizationFailure("Choose the Anthropic-signed Claude application.") }
        case "Claude Code":
            guard isClaudeCode(result.preferences.parentSigner) else { throw AuthorizationFailure("Choose the Anthropic-signed Claude Code application.") }
        case "herdr":
            guard result.preferences.name.lowercased() == "herdr" else { throw AuthorizationFailure("Choose the herdr executable or signed app.") }
        default: break
        }
        return result
    }

    static func isRex(_ preferences: LauncherPreferences) -> Bool {
        preferences.bundleIdentifier == "com.superlogical.rex"
            && preferences.parentSigner?.identifier == preferences.bundleIdentifier
            && preferences.parentSigner?.team == "AG92C3PT77"
    }

    static func isClaudeDesktop(_ preferences: LauncherPreferences) -> Bool {
        preferences.bundleIdentifier == "com.anthropic.claudefordesktop"
            && preferences.parentSigner?.identifier == preferences.bundleIdentifier
            && preferences.parentSigner?.team == "Q6L2SF6YDW"
    }

    static func isClaudeCode(_ signer: HelperSigner?) -> Bool {
        signer?.identifier == "com.anthropic.claude-code" && signer?.team == "Q6L2SF6YDW"
    }

    static func presetDefaults(_ preset: String?, from scanned: LauncherPreferences) -> LauncherPreferences {
        var defaults = LauncherPreferences(name: scanned.name, path: scanned.path)
        defaults.protectedToolPath = scanned.protectedToolPath
        defaults.parentSigner = scanned.parentSigner
        defaults.bundleIdentifier = scanned.bundleIdentifier
        let rex = preset == "Rex" && isRex(scanned)
        if rex || preset == "herdr" { defaults.detached = true }
        if rex || (preset == "ChatGPT" && scanned.isChatGPT) {
            var selected: [String: SelectedLauncherHelper] = [:]
            for (path, key) in scanned.helpers {
                guard let signer = scanned.helperSigners?[path], signer.team == scanned.parentSigner?.team else { continue }
                let exception = scanned.scannedExceptions?[path]
                switch (preset, signer.identifier) {
                case ("ChatGPT", "codex"):
                    guard exception == nil else { continue }
                case ("ChatGPT", "com.openai.codex.helper"):
                    guard signer.executableName == "Codex (Aperitif)",
                          exception == nil || exception == .hardenedWithLibraryValidationDisabled else { continue }
                case ("Rex", "com.superlogical.rex.server"):
                    guard signer.executableName == "rex", exception == nil else { continue }
                default: continue
                }
                var helper = SelectedLauncherHelper(name: (path as NSString).lastPathComponent, signer: signer)
                // Rex installs its signed server in Application Support before launching it.
                if rex { helper.allowOutsideBundle = true }
                helper.approvedException = exception
                selected[key] = helper
            }
            defaults.selectedHelpers = selected
        }
        if preset == "Claude" && isClaudeDesktop(scanned) {
            defaults.selectedHelpers = [ClaudeCodeHelper.key: ClaudeCodeHelper.selection]
        }
        if preset == "Claude Code" && isClaudeCode(scanned.parentSigner) {
            defaults.name = "Claude Code"
            defaults.allowLibraryValidationDisabled = true
        }
        return defaults
    }

    static func confirmLauncherException(_ preferences: LauncherPreferences, in window: NSWindow) async -> Bool {
        let approval = ApprovalConfirmation(title: "Add \(preferences.name) with library validation disabled?",
            details: preferences.path + "\n\n" + LauncherRuntimeProtection.hardenedWithLibraryValidationDisabled.exposureDescription,
            confirm: "Approve and Add Launcher", isSheet: true,
            context: ApprovalLayout.launcher(preferences.name, verification: nil, iconPath: preferences.path,
                                             width: ApprovalLayout.compactWidth - 2 * ApprovalLayout.margin, compact: true))
        return await withCheckedContinuation { continuation in
            window.beginSheet(approval) { response in
                continuation.resume(returning: response == .alertFirstButtonReturn)
            }
        }
    }

    private func inspect(_ url: URL, expecting id: String?, preset: String? = nil, pickHelper: Bool = false) {
        scan?.cancel()
        message("Checking launcher identity for \(url.lastPathComponent)…")
        scan = Task {
            do {
                let result = try await Self.scanLauncher(url, preset: preset)
                try Task.checkCancellation()
                guard id == nil || result.requirement == id else { throw AuthorizationFailure("The launcher’s identity changed.") }
                let key = result.requirement
                let preferences = snapshot?.settings.launchers[key] ?? LauncherPreferences(name: result.preferences.name, path: "")
                let newPreset = rows[key] == nil && snapshot?.settings.launchers[key] == nil && !pickHelper ? preset : nil
                let defaults = Self.presetDefaults(newPreset, from: result.preferences)
                if defaults.allowLibraryValidationDisabled == true {
                    guard let window = view.window,
                          await Self.confirmLauncherException(defaults, in: window)
                    else { message(""); return }
                    try Task.checkCancellation()
                }
                let row = rows[key] ?? install(key, preferences)
                row.show(result.preferences, preset: newPreset)
                row.scrollToVisible(row.bounds)
                message("")
                if pickHelper { row.presentPicker() }
            } catch {
                if !Task.isCancelled { message(error.localizedDescription) }
            }
        }
    }

    var pendingSettings: LauncherSettings? {
        let edits = rows.filter { $0.value.hasEdits }
        guard var next = snapshot?.settings, edits.values.allSatisfy({ !$0.missingSigner }) else { return nil }
        guard !edits.isEmpty else { return nil }
        for (id, row) in edits { next.launchers[id] = row.pendingRemoval ? nil : row.storageDraft }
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
        let ids = rows.filter { $0.value.hasEdits && !$0.value.pendingRemoval }.keys.sorted()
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

@MainActor final class LauncherSettingsRow: NSView {
    private let requirement: String
    private let baseline: LauncherPreferences
    private(set) var draft: LauncherPreferences
    private var locationScan: Task<Void, Never>?
    private var scanned: LauncherPreferences?
    private let remove = NSButton(checkboxWithTitle: "Remove on save", target: nil, action: nil)
    var pendingRemoval: Bool { remove.state == .on }
    @objc private func toggleRemoval() { didEdit?() }
    private let add = NSButton(title: "Add Helper…", target: nil, action: nil)
    var rescanURL: URL? { appURL?.pathExtension == "app" ? appURL : nil }
    private var appURL: URL?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let identity = NSTextField(wrappingLabelWithString: "")
    private let details = NSStackView()
    private let intermediaryList = NSStackView()
    private let helperList = NSStackView()
    private let disclosure = NSButton()
    private let includeClaudeCode = NSButton(checkboxWithTitle: "Include Claude Code", target: nil, action: nil)
    private let detached = NSButton(checkboxWithTitle: "Allow detached processes", target: nil, action: nil)
    var inspect: ((URL?) -> Void)?
    var didEdit: (() -> Void)?
    var missingSigner: Bool {
        draft.selectedHelpers?.values.contains { $0.allowOutsideBundle == true && ($0.signer == nil || draft.parentSigner == nil) } == true
    }
    var isEditable = true {
        didSet {
            guard oldValue != isEditable else { return }
            for control in [disclosure, detached, add, remove, includeClaudeCode] { control.isEnabled = isEditable }
            renderHelpers()
        }
    }
    var storageDraft: LauncherPreferences { draft.path.isEmpty || scanned == nil ? draft : draft.forStorage() }
    var hasEdits: Bool { pendingRemoval || storageDraft != baseline }
    var name: String { draft.name }

    init(id: String, preferences: LauncherPreferences, references: [String], legacy: Bool, observedPath: String?) {
        requirement = id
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
        intermediaryList.orientation = .vertical
        intermediaryList.alignment = .leading
        intermediaryList.spacing = 5
        helperList.orientation = .vertical; helperList.alignment = .leading; helperList.spacing = 5
        disclosure.isBordered = false; disclosure.imagePosition = .imageLeading
        disclosure.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        disclosure.contentTintColor = .secondaryLabelColor; disclosure.target = self; disclosure.action = #selector(toggleHelpers)
        detached.allowsMixedState = legacy && draft.detached == nil
        detached.state = detached.allowsMixedState ? .mixed : draft.detached == true ? .on : .off
        detached.toolTip = "Requires a previously verified launch chain. SSH always requires a live launcher."
        includeClaudeCode.target = self
        includeClaudeCode.action = #selector(toggleClaudeCode)
        includeClaudeCode.toolTip = "Apply Claude’s policies to the signed Claude Code download, including when launched from Terminal. " + LauncherRuntimeProtection.hardenedWithLibraryValidationDisabled.exposureDescription
        detached.target = self; detached.action = #selector(editDetached)
        let header = NSStackView(views: [title, NSView(), detached])
        header.alignment = .firstBaseline
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detached.setContentHuggingPriority(.required, for: .horizontal)
        add.target = self; add.action = #selector(chooseHelper)
        remove.target = self
        remove.action = #selector(toggleRemoval)
        remove.isHidden = !references.isEmpty
        let usage = NSTextField(wrappingLabelWithString: references.isEmpty
            ? "To assign this launcher, open a tool and add it under Execution Control."
            : "Used by " + references.joined(separator: ", "))
        usage.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        usage.textColor = .secondaryLabelColor
        for item in [header, identity, usage, remove, intermediaryList, includeClaudeCode, disclosure, helperList, add] { details.addArrangedSubview(item) }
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
            intermediaryList.widthAnchor.constraint(equalTo: details.widthAnchor),
            helperList.widthAnchor.constraint(equalTo: details.widthAnchor)
        ])
        renderHelpers(); updateControls()
    }
    required init?(coder: NSCoder) { nil }

    func reveal() {
        guard let window else { return }
        window.contentView?.layoutSubtreeIfNeeded()
        window.makeFirstResponder(detached)
        scrollToVisible(bounds)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        locationScan?.cancel()
        guard window != nil, scanned == nil, draft.selectedHelpers?.isEmpty == false, let url = rescanURL else { return }
        locationScan = Task { [weak self] in
            guard let result = try? await LauncherScan.inspect(url), !Task.isCancelled,
                  let self, self.scanned == nil, result.requirement == self.requirement else { return }
            self.scanned = result.preferences
            self.renderHelpers()
        }
    }

    func show(_ scanned: LauncherPreferences, preset: String? = nil) {
        draft.name = VerifiedLaunchersView.isClaudeCode(scanned.parentSigner) ? "Claude Code" : scanned.name
        if let path = scanned.protectedToolPath { draft.protectedToolPath = path }
        draft.path = scanned.path
        draft.bundleIdentifier = scanned.bundleIdentifier
        draft.parentSigner = scanned.parentSigner
        let url = URL(fileURLWithPath: scanned.path)
        appURL = url
        icon.image = NSWorkspace.shared.icon(forFile: scanned.path)
        title.stringValue = draft.name
        identity.stringValue = scanned.path
        identity.toolTip = scanned.path
        draft.selectedHelpers = draft.forStorage().selectedHelpers ?? [:]
        draft.helpers.removeAll()
        draft.helperSigners = nil
        self.scanned = scanned
        let defaults = VerifiedLaunchersView.presetDefaults(preset, from: scanned)
        if defaults.allowLibraryValidationDisabled == true {
            draft.allowLibraryValidationDisabled = true
        }
        if let value = defaults.detached {
            draft.detached = value
            detached.state = value ? .on : .off
        }
        if let helpers = defaults.selectedHelpers {
            draft.selectedHelpers?.merge(helpers) { existing, _ in existing }
        }
        for (path, key) in scanned.helpers where draft.selectedHelpers?[key] == nil {
            let signer = scanned.helperSigners?[path]
            if scanned.scannedExceptions?[path] == nil,
               preset == "Claude", VerifiedLaunchersView.isClaudeCode(signer) {
                draft.selectedHelpers?[key] = .init(name: (path as NSString).lastPathComponent, signer: signer)
            }
        }
        renderHelpers(); updateControls()
    }

    @objc private func chooseHelper() {
        inspect?(appURL)
    }

    func presentPicker() {
        guard let scanned, let window, isEditable else { return }
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.title = "Add Helper"
        let picker = LauncherHelperPicker(scan: scanned, selected: draft.selectedHelpers ?? [:]) { [weak self] path, outside in
            defer { window.endSheet(sheet); sheet.contentViewController = nil }
            guard let self, self.window === window, self.isEditable, let path, let key = scanned.helpers[path] else { return }
            var helper = SelectedLauncherHelper(name: (path as NSString).lastPathComponent, signer: scanned.helperSigners?[path])
            helper.approvedException = scanned.scannedExceptions?[path]
            helper.allowOutsideBundle = outside ? true : nil
            self.draft.selectedHelpers?[key] = helper
            self.helperList.isHidden = false
            self.renderHelpers(); self.updateControls()
        }
        let controller = NSHostingController(rootView: picker)
        sheet.contentViewController = controller
        sheet.setContentSize(controller.view.fittingSize)
        window.beginSheet(sheet)
    }

    @objc private func toggleHelpers() {
        helperList.isHidden.toggle()
        updateControls()
    }

    @objc private func revokeIntermediary(_ button: NSButton) {
        guard isEditable, let key = button.identifier?.rawValue,
              let identity = draft.allowedIntermediaries?.first(where: { $0.key.utf8.elementsEqual(key.utf8) }) else { return }
        draft.allowedIntermediaries?.remove(identity)
        if draft.allowedIntermediaries?.isEmpty == true { draft.allowedIntermediaries = nil }
        renderIntermediaries()
        didEdit?()
    }

    private func renderIntermediaries() {
        for child in intermediaryList.arrangedSubviews { child.removeFromSuperview() }
        intermediaryList.isHidden = draft.allowedIntermediaries?.isEmpty != false
        guard !intermediaryList.isHidden else { return }
        intermediaryList.addArrangedSubview(helperDetail("Always allowed intermediaries · All projects and tools"))
        for identity in (draft.allowedIntermediaries ?? []).sorted(by: { $0.key < $1.key }) {
            let label = NSTextField(wrappingLabelWithString: identity.label)
            label.toolTip = identity.key
            label.lineBreakMode = .byCharWrapping
            label.isSelectable = true
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let revoke = NSButton(title: "Revoke", target: self, action: #selector(revokeIntermediary))
            revoke.identifier = .init(identity.key)
            revoke.setAccessibilityLabel("Revoke " + identity.label + " for " + name)
            revoke.isEnabled = isEditable
            let row = NSStackView(views: [label, NSView(), revoke])
            intermediaryList.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: intermediaryList.widthAnchor).isActive = true
        }
    }

    private func renderHelpers() {
        renderIntermediaries()
        for child in helperList.arrangedSubviews { child.removeFromSuperview() }
        var locations = draft.helpers
        var located = Set(locations.values)
        for (path, key) in (scanned?.helpers ?? [:]).sorted(by: { $0.key < $1.key })
            where draft.selectedHelpers?[key] != nil && located.insert(key).inserted {
            locations[path] = key
        }
        for (key, helper) in (draft.selectedHelpers ?? [:]).sorted(by: { ($0.value.name, $0.key) < ($1.value.name, $1.key) }) where !located.contains(key) {
            addHelper(key, helper: helper, path: nil, depth: 1)
        }
        let paths = locations.keys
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
            for path in members {
                guard let key = locations[path] else { continue }
                let helper = draft.selectedHelpers?[key] ?? SelectedLauncherHelper(name: (path as NSString).lastPathComponent, signer: draft.helperSigners?[path])
                addHelper(key, helper: helper, path: path, depth: containers.count + 1)
            }
        }
    }

    private func helperDetail(_ value: String) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: value)
        label.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        label.textColor = .secondaryLabelColor; label.isSelectable = true; label.lineBreakMode = .byCharWrapping
        return label
    }

    private func addHelper(_ key: String, helper: SelectedLauncherHelper, path: String?, depth: Int) {
        let remove = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove " + helper.name) ?? NSImage(),
                              target: self, action: #selector(removeHelper(_:)))
        remove.identifier = .init(key); remove.isBordered = false; remove.isEnabled = isEditable
        let row = NSStackView()
        row.orientation = .vertical; row.alignment = .leading; row.spacing = 3
        row.edgeInsets = .init(top: 2, left: CGFloat(depth * 18), bottom: 5, right: 0)
        row.addArrangedSubview(NSStackView(views: [NSTextField(labelWithString: helper.name), remove]))
        if let signer = helper.signer {
            var text = signer.identifier
            if let team = signer.team, team != draft.parentSigner?.team { text += "  ·  Team ID  " + team }
            row.addArrangedSubview(helperDetail(text))
        }
        if let path { row.addArrangedSubview(helperDetail(appURL?.appendingPathComponent(path).path ?? path)) }
        let runtime = path.flatMap { scanned?.scannedExceptions?[$0] } ?? helper.approvedException
        var warnings = [runtime?.exposureDescription].compactMap { $0 }
        if helper.allowOutsideBundle == true { warnings.append("Allowed outside parent bundle") }
        for warning in warnings {
            let label = NSTextField(wrappingLabelWithString: warning)
            label.textColor = .systemOrange; row.addArrangedSubview(label)
        }
        helperList.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: helperList.widthAnchor).isActive = true
    }

    @objc private func removeHelper(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        draft.selectedHelpers?[key] = nil
        draft.helpers = draft.helpers.filter { $0.value != key }
        draft.helperSigners = draft.helperSigners?.filter { draft.helpers[$0.key] != nil }
        renderHelpers(); updateControls()
    }

    private func updateControls() {
        includeClaudeCode.isHidden = !VerifiedLaunchersView.isClaudeDesktop(draft)
        includeClaudeCode.state = draft.selectedHelpers?[ClaudeCodeHelper.key]?.allowOutsideBundle == true ? .on : .off
        disclosure.title = "Nested helpers (\(draft.helpers.count + (draft.selectedHelpers?.count ?? 0)))"
        disclosure.image = NSImage(systemSymbolName: helperList.isHidden ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        let pathOnly = draft.parentSigner == nil && draft.path.hasPrefix("/opt/bru/") && appURL?.pathExtension != "app"
        disclosure.isHidden = pathOnly
        if pathOnly { helperList.isHidden = true }
        add.isHidden = appURL != nil && appURL?.pathExtension != "app"
        didEdit?()
    }

    @objc private func toggleClaudeCode() {
        let key = ClaudeCodeHelper.key
        if draft.selectedHelpers == nil { draft.selectedHelpers = [:] }
        draft.helpers = draft.helpers.filter { $0.value != key }
        draft.helperSigners = draft.helperSigners?.filter { draft.helpers[$0.key] != nil }
        draft.selectedHelpers?[key] = includeClaudeCode.state == .on ? ClaudeCodeHelper.selection : nil
        renderHelpers(); updateControls()
    }

    @objc private func editDetached() {
        detached.allowsMixedState = false; draft.detached = detached.state == .on
        updateControls()
    }
}

private struct LauncherHelperPicker: View {
    let scan: LauncherPreferences
    let selected: [String: SelectedLauncherHelper]
    let finish: (String?, Bool) -> Void
    @State private var selection: String?
    @State private var outside = false
    @State private var confirming = false

    private var current: SelectedLauncherHelper? {
        selection.flatMap { scan.helpers[$0] }.flatMap { selected[$0] }
    }

    private var exception: LauncherRuntimeProtection? {
        selection.flatMap { scan.scannedExceptions?[$0] }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Helper to \(scan.name)").font(.headline)
            NestedHelperList(scan: scan, selected: Set(selected.keys), showRuntimeWarnings: true, selection: $selection)
                .onChange(of: selection) { outside = current?.allowOutsideBundle == true }
            Toggle("Allow this helper outside its parent bundle", isOn: $outside)
                .disabled(selection == nil)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil, false) }.keyboardShortcut(.cancelAction)
                Button(current == nil ? "Add Helper" : "Update Helper") {
                    if exception != nil || outside { confirming = true }
                    else { finish(selection, outside) }
                }
                .disabled(selection == nil || (current != nil && current?.approvedException == exception && (current?.allowOutsideBundle == true) == outside))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 400)
        .alert("Approve exceptions for \((selection as NSString?)?.lastPathComponent ?? "helper")?", isPresented: $confirming) {
            Button("Cancel", role: .cancel) {}
            Button("Approve") { finish(selection, outside) }
        } message: {
            Text(([exception?.exposureDescription, outside ? "Copies with this signing identity can use the launcher’s permissions outside its bundle." : nil].compactMap { $0 }).joined(separator: "\n\n"))
        }
    }
}

struct NestedHelperList: View {
    let scan: LauncherPreferences
    let selected: Set<String>
    let showRuntimeWarnings: Bool
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(scan.helpers.keys.sorted(), id: \.self) { path in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text((path as NSString).lastPathComponent)
                        if let key = scan.helpers[path], selected.contains(key) {
                            Label("Added", systemImage: "checkmark").font(.caption)
                        }
                    }
                    Text(path).font(.caption).foregroundStyle(.secondary)
                    if showRuntimeWarnings, let risk = scan.scannedExceptions?[path] {
                        Label(risk.exposureDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                .tag(path)
            }
        }
        .overlay { if scan.helpers.isEmpty { Text("No eligible nested helpers found.").foregroundStyle(.secondary) } }
    }
}
