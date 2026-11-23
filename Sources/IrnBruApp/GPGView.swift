import AppKit
import SwiftUI
import IrnBruCore
import IrnBruAuthorization

@MainActor final class GPGView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private var state: GPGSnapshot?
    private var policyLaunchers: Set<String>?
    private let gateContainer = NSStackView()
    private var loadedSlot: Int?
    private var busy = false
    private var loading = false
    private var timer: Timer?
    private let table = NSTableView()
    private var selectedSlot: Int { max(1, table.selectedRow + 1) }
    private let launchers = NSPopUpButton()
    private let assignedKey = NSPopUpButton()
    private let rename = NSButton(title: "Rename…", target: nil, action: nil)
    private let copy = NSButton(title: "Copy Public Key", target: nil, action: nil)
    private let launcherOptions = NSStackView()
    private let launcherEmpty = NSTextField(wrappingLabelWithString: "Verified Launchers appear here after requesting a signature.")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gate: GitHubView
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; gate = GitHubView(tool: "gpg", peer: peer); super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        table.dataSource = self; table.delegate = self; table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = true; table.allowsEmptySelection = false
        table.setAccessibilityLabel("GPG signing keys")
        for title in ["Signing key", "Verified Launchers"] {
            let column = NSTableColumn(identifier: .init(title))
            column.title = title; column.width = 220; column.minWidth = 110
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.documentView = table; scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        launchers.setAccessibilityLabel("GPG Verified Launcher"); launchers.target = self; launchers.action = #selector(selection)
        assignedKey.setAccessibilityLabel("Assigned signing key"); assignedKey.target = self; assignedKey.action = #selector(assignKey)
        let generate = NSButton(title: "Generate Signing Key…", target: self, action: #selector(generateKey))
        let add = NSButton(title: "Import Private Key…", target: self, action: #selector(importKey))
        rename.target = self; rename.action = #selector(renameKey); rename.isEnabled = false
        copy.target = self; copy.action = #selector(copyPublic); copy.isEnabled = false
        let command = NSHostingView(rootView: TerminalSnippet(command: "git config --global gpg.program /Applications/IrnBru.app/Contents/MacOS/bru-gpg"))
        command.sizingOptions = [.minSize, .intrinsicContentSize]
        let protection = NSTextField(wrappingLabelWithString: "IrnBru stores your private signing keys in the macOS Keychain. Only the IrnBru helper can read those entries. It checks each signing request against your approval rules and returns the signature to Git.")
        let keyGuidance = NSTextField(wrappingLabelWithString: "Use the default key for your own commits. Create a separate key for each agent and assign it under Launcher key assignments so you can tell who signed each commit.")
        let note = NSTextField(wrappingLabelWithString: "Run this command to use IrnBru as your default Git signing program.")
        let gitKey = NSTextField(wrappingLabelWithString: """
            Git can request a key before signing. Replace <fingerprint> with the key’s OpenPGP fingerprint.
            For this repository: git config --local user.signingKey <fingerprint>
            For one commit: git commit --gpg-sign=<fingerprint>
            IrnBru currently uses the launcher’s assigned key or the default key, even when Git requests a fingerprint. You can choose another key when approving a request.
            """)
        gitKey.isSelectable = true
        let selectorNote = NSTextField(wrappingLabelWithString: "Verified Launchers use the first signing key unless you assign another. Signing approval applies to every key.")
        launcherOptions.orientation = .vertical; launcherOptions.alignment = .leading; launcherOptions.spacing = 10
        for item in [NSStackView(views: [NSTextField(labelWithString: "Verified Launcher:"), launchers]), NSStackView(views: [NSTextField(labelWithString: "Signing key:"), assignedKey])] { launcherOptions.addArrangedSubview(item) }
        let setup = ToolLayout.section("Sign Git commits with IrnBru", [protection, keyGuidance, note, command, gitKey], bordered: true)
        command.widthAnchor.constraint(lessThanOrEqualTo: note.widthAnchor).isActive = true
        let heading = NSTextField(labelWithString: "Signing keys")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let actions = NSStackView(views: [NSView(), generate, add, rename, copy])
        for item in [setup, heading, scroll, actions, status] {
            view.addArrangedSubview(item)
        }
        for item in [setup, scroll] {
            item.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        actions.trailingAnchor.constraint(equalTo: view.trailingAnchor).isActive = true
        gateContainer.orientation = .vertical
        gateContainer.alignment = .leading
        ToolLayout.addExecutionControl(gate.view, to: gateContainer)
        view.addArrangedSubview(gateContainer)
        gateContainer.isHidden = true
        gate.policyLaunchersChanged = { [weak self] ids in
            guard let self, self.policyLaunchers != ids else { return }
            self.policyLaunchers = ids
            let rows = IndexSet(integersIn: 0..<(self.state?.configuration.keyCount ?? 0))
            self.table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 1))
            self.updateGate()
        }
        view.addArrangedSubview(ToolLayout.disclosure("Launcher key assignments", [selectorNote, launcherEmpty, launcherOptions]))
        view.addArrangedSubview(message)
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    private var key: String { GPGConfiguration.account(selectedSlot) }

    func numberOfRows(in tableView: NSTableView) -> Int {
        state.map { $0.configuration.keyCount + 1 } ?? 0
    }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? {
        guard let state else { return nil }
        let configuration = state.configuration
        let number = row + 1
        if tableColumn?.identifier.rawValue == "Signing key" {
            return number > configuration.keyCount ? "New signing key…" : title(for: number)
        }
        guard number <= configuration.keyCount else { return "" }
        return launchers(for: number).map { String($0.count) } ?? "…"
    }
    private func launchers(for slot: Int) -> Set<String>? {
        guard let configuration = state?.configuration else { return nil }
        return policyLaunchers?.filter { configuration.slot(for: [$0]) == slot }
    }
    private func updateGate() {
        let slot = selectedSlot
        gate.launcherAdded = { [weak self, configuration = state?.configuration] id in
            guard let self, let configuration, configuration.slot(for: [id]) != slot else { return }
            self.submit(generation: configuration.generation, action: "launcher", slot: slot, launcher: id)
        }
        gate.policyTable.visibleLauncherIDs = launchers(for: selectedSlot) ?? []
        gateContainer.isHidden = selectedSlot > (state?.configuration.keyCount ?? 0)
    }
    func tableViewSelectionDidChange(_ notification: Notification) { selection(); refresh() }
    private func title(for number: Int) -> String { state?.configuration.displayName(for: number) ?? "Key \(number)" }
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
            let previous = self.launchers.selectedItem?.representedObject as? String
            let changed = self.state?.configuration.generation != state.configuration.generation || self.state?.launchers != state.launchers
            let selected = self.selectedSlot
            self.loadedSlot = requestedSlot
            self.state = state
            if changed {
                self.table.reloadData()
                self.table.selectRowIndexes(IndexSet(integer: min(selected - 1, state.configuration.keyCount)), byExtendingSelection: false)
                self.assignedKey.removeAllItems()
                for index in 0..<state.configuration.keyCount {
                    self.assignedKey.menu?.addItem(NSMenuItem(title: self.title(for: index + 1), action: nil, keyEquivalent: ""))
                    self.assignedKey.lastItem?.tag = index + 1
                }
            }
            self.launchers.removeAllItems()
            for requirement in Set(state.launchers.keys).union(state.configuration.launcherSlots.keys).sorted() {
                let item = NSMenuItem(title: state.launchers[requirement] ?? requirement, action: nil, keyEquivalent: "")
                item.representedObject = requirement
                self.launchers.menu?.addItem(item)
                if requirement == previous { self.launchers.selectItem(at: self.launchers.numberOfItems - 1) }
            }
            if let error = state.error { self.message.stringValue = error }
            self.selection()
        } }
    }
    @objc private func selection() {
        updateGate()
        if selectedSlot > (state?.configuration.keyCount ?? 0) {
            status.stringValue = "Generate or import a signing key."
        } else if loadedSlot != selectedSlot {
            status.stringValue = "Loading public key…"
        } else if state?.configuration.publicKeys[key] != nil {
            status.stringValue = "Signing key stored in IrnBru. Copy its public key to register it with GitHub or another verifier."
        } else {
            status.stringValue = "Public key unavailable."
        }
        rename.isEnabled = table.selectedRow >= 0 && selectedSlot <= (state?.configuration.keyCount ?? 0) && !busy
        copy.isEnabled = state?.configuration.publicKeys[key] != nil && !busy
        launcherOptions.isHidden = launchers.numberOfItems == 0
        launcherEmpty.isHidden = launchers.numberOfItems != 0
        let launcher = launchers.selectedItem?.representedObject as? String
        assignedKey.isEnabled = launcher != nil && assignedKey.numberOfItems > 0 && !busy
        assignedKey.selectItem(withTag: launcher.flatMap { state?.configuration.launcherSlots[$0] } ?? 1)
    }
    @objc private func copyPublic() {
        guard let value = state?.configuration.publicKeys[key] else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
    @objc private func assignKey() {
        guard let state, let launcher = launchers.selectedItem?.representedObject as? String else { return }
        submit(generation: state.configuration.generation, action: "launcher", slot: assignedKey.selectedTag(), launcher: launcher)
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
        guard let state, table.selectedRow >= 0 else { return }
        let number = selectedSlot
        let alert = NSAlert(); alert.messageText = "\(credential == nil ? "Generate" : "Import") \(state.configuration.displayName(for: number))?"
        let replacement = number <= state.configuration.keyCount ? "This replaces any key in this slot. " : ""
        alert.informativeText = replacement + "Keep an independent backup of imported keys. IrnBru only exports public keys."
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
    private func submit(generation: UUID, action: String, slot: Int, name: String = "", email: String = "", credential: GPGCredential? = nil, launcher: String? = nil) {
        guard !busy, let peer = peer(), let data = try? JSONEncoder().encode(GPGEdit(generation: generation, action: action, slot: slot, name: name, email: email, credential: credential, launcher: launcher)) else { return }
        busy = true; message.stringValue = "Updating GPG signing…"
        peer.changeGPG(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }; self.busy = false; self.message.stringValue = error ?? "GPG signing updated."; self.refresh()
        } }
    }
}
