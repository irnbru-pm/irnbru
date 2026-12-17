import AppKit
import SwiftUI
import IrnBruUI
import IrnBruCore
import IrnBruAuthorization

@MainActor final class GPGView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private var state: GPGSnapshot?
    private let gateContainer = NSStackView()
    private let assignments = NSStackView()
    private var newlyAddedSlot: Int?
    private var busy = false
    private var loading = false
    private var timer: Timer?
    private let scroll = CredentialTableScrollView()
    private let table = NSTableView()
    private let fingerprintColumn = NSTableColumn(identifier: .init("Fingerprint"))
    private let fingerprintFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private let cellInset: CGFloat = 6
    private var slots: [Int] = []
    private var selectedSlot: Int { slots.indices.contains(table.selectedRow) ? slots[table.selectedRow] : slots.first ?? 1 }
    private let keyActions = NSSegmentedControl()
    private let addMenu = NSMenu()

    private let rename = NSButton(title: "Rename…", target: nil, action: nil)
    private let copy = NSButton(title: "Copy Public Key", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gate: GitHubView
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; gate = GitHubView(tool: "gpg", peer: peer); super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("GPG signing keys")
        for title in ["Signing Key", "Verified Launchers", "Fingerprint", "iCloud Sync", "Available When Locked"] {
            let column = title == "Fingerprint" ? fingerprintColumn : NSTableColumn(identifier: .init(title))
            column.title = title == "Verified Launchers" ? "№ Verified Launchers" : title
            column.width = title == "Fingerprint" ? 110 : title == "Verified Launchers" ? 150 : 220
            column.minWidth = 110
            column.isEditable = false
            table.addTableColumn(column)
        }
        fingerprintColumn.resizingMask = .userResizingMask
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.configure(table: table)
        keyActions.segmentCount = 2
        keyActions.segmentStyle = .rounded
        keyActions.trackingMode = .momentary
        keyActions.target = self
        keyActions.action = #selector(performKeyAction(_:))
        for (index, action) in [("plus", "Add signing key"), ("minus", "Delete selected signing key")].enumerated() {
            keyActions.setImage(NSImage(systemSymbolName: action.0, accessibilityDescription: action.1), forSegment: index)
            keyActions.setToolTip(action.1, forSegment: index)
            keyActions.setWidth(24, forSegment: index)
            keyActions.setEnabled(false, forSegment: index)
        }
        addMenu.addItem(withTitle: "Generate New Key…", action: #selector(generateKey), keyEquivalent: "").target = self
        addMenu.addItem(withTitle: "Import Private Key…", action: #selector(importKey), keyEquivalent: "").target = self
        status.isSelectable = true
        rename.target = self; rename.action = #selector(renameKey); rename.isEnabled = false
        copy.target = self; copy.action = #selector(copyPublic); copy.isEnabled = false
        let protection = NSTextField(wrappingLabelWithString: "IrnBru stores your private signing keys in the macOS Keychain. Only the IrnBru helper can read those entries. It checks each signing request against your approval rules and returns the signature to Git.")
        let agentKeyNote = NSTextField(wrappingLabelWithString: "Consider using a separate signing key for agent commits. You can assign it to your agents in Automatic Signing below.")
        agentKeyNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        agentKeyNote.textColor = .secondaryLabelColor
        let commands = NSHostingView(rootView: GPGSetupCommands())
        commands.sizingOptions = [.intrinsicContentSize]
        let setup = ToolLayout.section("Sign Git commits with IrnBru", [protection, agentKeyNote], accessory: commands, alignment: .top, bordered: true)
        let keyGuidance = NSTextField(wrappingLabelWithString: "Git uses the requested key, the launcher’s assigned key, or the first key, in that order. If Git leaves the choice open, you can change the key during approval. A blessed script with gpg-signing permission can use the selected key. Other callers need approval unless their launcher is assigned that key.")
        keyGuidance.textColor = .secondaryLabelColor
        keyGuidance.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        view.addArrangedSubview(setup)
        setup.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        let guidanceColumn = NSView()
        guidanceColumn.addSubview(keyGuidance)
        keyGuidance.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            keyGuidance.leadingAnchor.constraint(equalTo: guidanceColumn.leadingAnchor),
            keyGuidance.trailingAnchor.constraint(equalTo: guidanceColumn.trailingAnchor),
            keyGuidance.topAnchor.constraint(equalTo: guidanceColumn.topAnchor),
            keyGuidance.bottomAnchor.constraint(equalTo: guidanceColumn.bottomAnchor),
        ])
        let actions = NSStackView(views: [guidanceColumn, NSView(), rename, copy, keyActions])
        ToolLayout.addGroup("Signing Keys", [scroll, actions, status], to: view)
        keyGuidance.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        guidanceColumn.widthAnchor.constraint(equalTo: scroll.widthAnchor, multiplier: 0.5).isActive = true
        actions.trailingAnchor.constraint(equalTo: scroll.trailingAnchor).isActive = true
        gateContainer.orientation = .vertical
        gateContainer.alignment = .leading
        assignments.orientation = .vertical; assignments.alignment = .leading
        ToolLayout.addGroup("Automatic Signing", [assignments, gate.view], to: gateContainer)
        ToolLayout.addGroup("Authorization History", [gate.history], to: gateContainer)
        view.addArrangedSubview(gateContainer)
        gateContainer.isHidden = true
        view.addArrangedSubview(message)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    private var key: String { GPGConfiguration.account(selectedSlot) }

    func numberOfRows(in tableView: NSTableView) -> Int {
        slots.count
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let state, let column = tableColumn else { return nil }
        guard slots.indices.contains(row) else { return nil }
        let slot = slots[row]
        let text: String
        switch column.identifier.rawValue {
        case "Signing Key": text = state.configuration.displayName(for: slot)
        case "Verified Launchers": text = String(state.configuration.launcherSlots.values.count { $0 == slot })
        case "iCloud Sync": text = state.storage?[slot]?.iCloudSync ?? "—"
        case "Available When Locked": text = state.storage?[slot]?.availableWhenLocked ?? "—"
        case "Fingerprint": text = state.fingerprints[slot] ?? "Unavailable"
        default: return nil
        }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = column.identifier
        if cell.textField == nil {
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail
            if column.identifier.rawValue == "Fingerprint" {
                label.font = fingerprintFont
                label.isSelectable = true
            }
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: cellInset),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -cellInset),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
            ])
        }
        cell.textField?.stringValue = text
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { selection(); refresh() }
    private func refresh() {
        guard !loading, !busy, let peer = peer() else { return }; loading = true
        let requestedSlot = selectedSlot
        peer.gpgState(requestedSlot) { [weak self] data, error in Task { @MainActor in
            guard let self else { return }
            defer {
                self.loading = false
                if requestedSlot != self.selectedSlot { self.refresh() }
            }
            guard let data, data.count <= 2 * 1024 * 1024, let state = try? JSONDecoder().decode(GPGSnapshot.self, from: data) else { self.message.stringValue = error ?? "GPG signing unavailable."; return }
            self.present(state)
        } }
    }
    func present(_ snapshot: GPGSnapshot) {
        let selected = newlyAddedSlot ?? selectedSlot
        let reload = state?.configuration.generation != snapshot.configuration.generation
            || state?.configuration.launcherSlots != snapshot.configuration.launcherSlots
            || state?.storage != snapshot.storage || state?.launchers != snapshot.launchers || state?.fingerprints != snapshot.fingerprints || newlyAddedSlot != nil
        if state?.fingerprints != snapshot.fingerprints {
            let longest = snapshot.fingerprints.values.max { $0.count < $1.count } ?? "Unavailable"
            let textWidth = (longest as NSString).size(withAttributes: [.font: fingerprintFont]).width
            let width = ceil(textWidth) + 2 * cellInset + 4 // NSTextField adds two points on each side.
            fingerprintColumn.minWidth = max(110, width)
            fingerprintColumn.width = fingerprintColumn.minWidth
        }
        state = snapshot
        if reload {
            slots = snapshot.configuration.keySlots
            renderAssignments(snapshot)
            scroll.reloadData(selecting: slots.firstIndex(of: selected) ?? table.selectedRow)
            if slots.contains(selected) { newlyAddedSlot = nil }
        }
        selection()
    }
    @objc private func selection() {
        let count = slots.count
        gateContainer.isHidden = count == 0
        gate.newSigningAssignmentSlot = selectedSlot
        status.isHidden = count > 0
        status.stringValue = "Generate or import a signing key."
        rename.isEnabled = slots.indices.contains(table.selectedRow) && !busy
        keyActions.setEnabled(state != nil && !busy, forSegment: 0)
        keyActions.setEnabled(rename.isEnabled, forSegment: 1)
        copy.isEnabled = state?.configuration.publicKeys[key] != nil && !busy

    }
    private func renderAssignments(_ snapshot: GPGSnapshot) {
        for row in assignments.arrangedSubviews { row.removeFromSuperview() }
        func row(_ first: NSView, _ rest: [NSView]) {
            first.widthAnchor.constraint(equalToConstant: 200).isActive = true
            let line = NSStackView(views: [first] + rest)
            line.spacing = 14
            assignments.addArrangedSubview(line)
        }
        func header(_ text: String) -> NSTextField {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            return label
        }
        row(header("Verified Launcher"), [header("Automatically sign with")])
        let config = snapshot.configuration
        for id in config.launcherSlots.keys.sorted(by: { (snapshot.launchers[$0] ?? "", $0) < (snapshot.launchers[$1] ?? "", $1) }) {
            let divider = NSBox()
            divider.boxType = .separator
            assignments.addArrangedSubview(divider)
            divider.widthAnchor.constraint(equalTo: assignments.widthAnchor).isActive = true
            let picker = NSPopUpButton()
            picker.identifier = .init(id)
            for slot in slots {
                let item = NSMenuItem(title: config.displayName(for: slot), action: nil, keyEquivalent: "")
                item.tag = slot
                picker.menu?.addItem(item)
            }
            picker.selectItem(withTag: config.launcherSlots[id]!)
            picker.setAccessibilityLabel("Automatically sign with")
            picker.target = self; picker.action = #selector(changeAssignment(_:))
            let remove = NSButton(image: NSImage(systemSymbolName: "minus.circle", accessibilityDescription: "Remove assignment")!, target: self, action: #selector(changeAssignment(_:)))
            remove.identifier = .init(id); remove.isBordered = false
            let stored = snapshot.launchers[id]
            let name = stored == id || stored == nil ? launcherBundleIdentifier(id) ?? "Verified Launcher" : stored!
            row(launcherIdentityColumn(id, displayName: name).0, [picker, remove])
        }
    }
    @objc private func changeAssignment(_ sender: NSControl) {
        guard let id = sender.identifier?.rawValue, let expected = state?.configuration.launcherSlots[id], let service = peer() else { return }
        let slot = (sender as? NSPopUpButton)?.selectedTag()
        if let state { renderAssignments(state) }
        service.launcherSettings { [weak self] data, error in Task { @MainActor in
            guard let self else { return }
            guard let data, var settings = (try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data))?.settings,
                  settings.launchers[id]?.automaticSigningSlot == expected else {
                self.message.stringValue = error ?? "The launcher assignment changed. Review the current key."
                self.refresh(); return
            }
            settings.launchers[id]?.automaticSigningSlot = slot
            do {
                let data = try JSONEncoder().encode(settings)
                guard let service = self.peer() else { self.message.stringValue = "Launcher settings unavailable."; return }
                service.setLauncherSettings(data) { failure in Task { @MainActor in
                    self.message.stringValue = failure ?? ""; self.refresh()
                } }
            } catch { self.message.stringValue = error.localizedDescription }
        } }
    }
    @objc private func performKeyAction(_ sender: NSSegmentedControl) {
        guard !busy else { return }
        if sender.selectedSegment == 0 {
            addMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.minY), in: sender)
            return
        }
        guard sender.selectedSegment == 1, slots.indices.contains(table.selectedRow),
              let config = state?.configuration, let window = view.window, window.attachedSheet == nil else { return }
        let slot = selectedSlot
        let alert = NSAlert()
        alert.messageText = "Delete signing key ‘\(config.displayName(for: slot))’?"
        alert.informativeText = "This permanently deletes the private key from the Keychain and removes its automatic signing assignments."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Key").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn {
                self?.submit(generation: config.generation, action: "delete", slot: slot)
            }
        }
    }
    @objc private func copyPublic() {
        guard let value = state?.configuration.publicKeys[key] else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
    @objc private func renameKey() {
        guard !busy, let config = state?.configuration, let window = view.window, window.attachedSheet == nil else { return }
        let slot = selectedSlot
        let alert = NSAlert()
        alert.messageText = "Rename signing key"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = config.keyNames[slot] ?? "Key \(slot)"
        field.setAccessibilityLabel("Signing key name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Rename"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn {
                self?.submit(generation: config.generation, action: "rename", slot: slot, name: field.stringValue)
            }
        }
    }
    @objc private func generateKey() { ask(credential: nil) }
    @objc private func importKey() {
        guard !busy, let window = view.window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "Choose an armored OpenPGP private key. The original file is unchanged."
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            do {
                let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
                let data = try file.read(upToCount: 1024 * 1024 + 1) ?? Data()
                guard data.count <= 1024 * 1024, let key = String(data: data, encoding: .utf8), key.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("-----BEGIN PGP PRIVATE KEY BLOCK-----") else { throw AuthorizationFailure("Choose an armored OpenPGP private key, not a public key.") }
                self?.ask(credential: key, followingPicker: true)
            } catch {
                let alert = NSAlert(); alert.messageText = "Cannot import this key"; alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: window)
            }
        }
    }
    private func ask(credential: String?, followingPicker: Bool = false) {
        guard !busy, let window = view.window, followingPicker || window.attachedSheet == nil else { return }
        guard let state else { return }
        let number = state.configuration.keyCount + 1
        let alert = NSAlert(); alert.messageText = "\(credential == nil ? "Generate" : "Import") \(state.configuration.displayName(for: number))?"
        alert.informativeText = "Keep an independent backup of imported keys. IrnBru only exports public keys."
        alert.addButton(withTitle: credential == nil ? "Generate Key" : "Import Key"); alert.addButton(withTitle: "Cancel")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: credential == nil ? 64 : 28))
        let name = NSTextField(frame: NSRect(x: 0, y: 36, width: 360, height: 28)); name.placeholderString = "Name"; name.setAccessibilityLabel("Signing identity name")
        let email = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 28)); email.placeholderString = "Email"; email.setAccessibilityLabel("Signing identity email")
        let passphrase = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 28)); passphrase.placeholderString = "Passphrase (if encrypted)"; passphrase.setAccessibilityLabel("GPG key passphrase")
        if credential == nil { fields.addSubview(name); fields.addSubview(email); name.nextKeyView = email; alert.window.initialFirstResponder = name }
        else { fields.addSubview(passphrase); alert.window.initialFirstResponder = passphrase }
        alert.accessoryView = fields
        alert.beginSheetModal(for: window) { [weak self] result in
            defer { passphrase.stringValue = "" }
            guard result == .alertFirstButtonReturn else { return }
            self?.submit(generation: state.configuration.generation, action: credential == nil ? "generate" : "import", slot: number, name: name.stringValue, email: email.stringValue, credential: credential.map { GPGCredential(privateKey: $0, passphrase: passphrase.stringValue) })
        }
    }
    private func submit(generation: UUID, action: String, slot: Int, name: String = "", email: String = "", credential: GPGCredential? = nil) {
        guard !busy, let peer = peer(), let data = try? JSONEncoder().encode(GPGEdit(generation: generation, action: action, slot: slot, name: name, email: email, credential: credential)) else { return }
        busy = true; selection(); message.stringValue = "Updating GPG signing…"
        peer.changeGPG(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }
            self.busy = false
            self.selection()
            if error == nil && (action == "generate" || action == "import") { self.newlyAddedSlot = slot }
            self.message.stringValue = error ?? "GPG signing updated."
            self.refresh()
        } }
    }
}

private struct GPGSetupCommands: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("git config --global gpg.program bru")
                .padding(.bottom, 16)
            row("git commit --gpg-sign=<fingerprint>", comment: "commit with a specific key")
            row("git config --local user.signingKey <fingerprint>", comment: "make it the repo default")
        }
        .font(.system(.body, design: .monospaced))
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.vertical, 12)
        .foregroundStyle(.white)
        .modifier(OutlinedTerminalPanel())
    }

    private func row(_ command: String, comment: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let comment {
                Text("# " + comment).foregroundStyle(.white.opacity(0.8))
            }
            HStack {
                Text("$ " + command).textSelection(.enabled)
                Spacer(minLength: 12)
                CopyCommandButton(command: command)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
