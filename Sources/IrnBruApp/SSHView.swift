import AppKit
import IrnBruUI
import IrnBruCore
import IrnBruAuthorization

@MainActor final class SSHView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let peer: () -> EngineService?
    var availabilityChanged: ((Bool) -> Void)?
    private var availabilityRequest = UUID()
    private var state: SSHAgentSnapshot?
    private var timer: Timer?
    private var loading = false
    private var busy = false
    private let enabled = NSSwitch()
    let table = NSTableView()
    private let importButton = NSButton(title: "Import Passphrase…", target: nil, action: nil)
    private let removeButton = NSButton(title: "Remove…", target: nil, action: nil)
    private let copyButton = NSButton(title: "Copy Public Key", target: nil, action: nil)
    private let publicKey = NSTextField(wrappingLabelWithString: "")
    private let socket = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gateHeading: NSTextField
    private let gateContainer = NSStackView()
    private let gateContent = NSStackView()
    private let emptyPolicy = GatePolicyTable(tool: .ssh) { _, completion in completion("Key is not enrolled.") }
    private let gateMessage = NSTextField(wrappingLabelWithString: "")
    private var gate: GitHubView?
    private var gateID: String?
    private var rows: [SSHKeyRow] { state?.keys ?? [] }
    private var row: SSHKeyRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }
    private var selected: SSHAgentCredential? { state?.configuration.credentials.first { $0.id == row?.credentialID } }

    init(peer: @escaping () -> EngineService?) {
        gateHeading = ToolLayout.addGroup("Execution Control", [gateContent], to: gateContainer)
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        gateContainer.orientation = .vertical; gateContainer.alignment = .leading
        gateContent.orientation = .vertical; gateContent.alignment = .leading
        gateContent.addArrangedSubview(emptyPolicy)
        gateContent.addArrangedSubview(gateMessage)
        enabled.setAccessibilityLabel("Use IrnBru as your SSH agent")
        enabled.isEnabled = false
        enabled.controlSize = .regular
        enabled.setContentHuggingPriority(.required, for: .horizontal)
        enabled.setContentHuggingPriority(.required, for: .vertical)
        enabled.target = self; enabled.action = #selector(toggle)
        importButton.target = self; importButton.action = #selector(importPassphrase)
        removeButton.target = self; removeButton.action = #selector(remove)
        copyButton.target = self; copyButton.action = #selector(copyPublic)
        table.delegate = self; table.dataSource = self; table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = true; table.allowsEmptySelection = true
        table.setAccessibilityLabel("SSH keys")
        for (id, title, width) in [("key", "Key", 220.0), ("support", "Support", 250.0), ("passphrase", "Passphrase", 190.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.minWidth = 110; table.addTableColumn(column)
        }
        let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder; scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: 220).isActive = true
        publicKey.isSelectable = true; socket.isSelectable = true; message.isSelectable = true
        let on = NSTextField(wrappingLabelWithString: "Turning this on configures IrnBru as the SSH agent for all hosts and sets the Git SSH transport for existing repositories and new clones. IrnBru backs up ~/.ssh/config before editing it.")
        let off = NSTextField(wrappingLabelWithString: "Turning this off removes IrnBru’s SSH and global Git routing entries.")
        let note = NSTextField(wrappingLabelWithString: "Keys stay in ~/.ssh. IrnBru stores their passphrases and approves authentication. Clients receive signatures, never passphrases or private keys.")
        note.textColor = .secondaryLabelColor
        let columns = NSStackView(views: [on, off, note])
        columns.distribution = .fillEqually
        columns.alignment = .top
        columns.spacing = 20
        let setup = ToolLayout.section("Use IrnBru as your SSH agent", [columns], accessory: enabled)
        columns.trailingAnchor.constraint(equalTo: enabled.leadingAnchor, constant: -20).isActive = true
        for label in [on, off, note] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.setContentHuggingPriority(.defaultLow, for: .horizontal)
        }

        let heading = NSTextField(labelWithString: "Keys")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let details = ToolLayout.disclosure("Selected key and connection", [publicKey, socket])
        let actions = NSStackView(views: [importButton, removeButton, copyButton])
        let footer = NSStackView(views: [details, actions])
        details.setContentHuggingPriority(.defaultLow, for: .horizontal)
        actions.setContentHuggingPriority(.required, for: .horizontal)
        footer.alignment = .top
        actions.trailingAnchor.constraint(equalTo: footer.trailingAnchor).isActive = true
        for item in [setup, heading, scroll, footer, gateContainer, message] {
            view.addArrangedSubview(item)
            item.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        selectKey()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.view.window?.isVisible == true { self?.refresh() } }
        }
        refresh()
    }
    func invalidateAvailability() {
        availabilityRequest = UUID()
        loading = false
    }

    func refresh() {
        guard !loading, !busy, let peer = peer() else { return }
        loading = true
        let token = availabilityRequest
        peer.sshState { [weak self] data, error in Task { @MainActor in
            guard let self, self.availabilityRequest == token else { return }; self.loading = false
            guard let data, data.count <= 256 * 1024, let state = try? JSONDecoder().decode(SSHAgentSnapshot.self, from: data) else {
                self.availabilityChanged?(false)
                self.message.stringValue = error ?? "SSH Agent unavailable."; return
            }
            self.update(state)
        } }
    }
    func update(_ state: SSHAgentSnapshot) {
        availabilityChanged?(state.configuration.enabled && state.error == nil)
        let previous = row?.path, changed = rows != state.keys
        enabled.isEnabled = !busy
        let selectFirst = rows.isEmpty
        self.state = state; enabled.state = state.configuration.enabled ? .on : .off
        socket.stringValue = "Socket: \(state.socketPath)"
        if changed {
            table.reloadData()
            if let previous, let index = state.keys.firstIndex(where: { $0.path == previous }) {
                table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            } else if selectFirst && !state.keys.isEmpty {
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            } else { table.deselectAll(nil) }
        }
        if let error = state.error { message.stringValue = error }
        selectKey()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        guard rows.indices.contains(index), let column = tableColumn else { return nil }
        let key = rows[index]
        let text: String
        switch column.identifier.rawValue {
        case "key": text = key.displayName
        case "support": text = key.status
        default: text = key.passphraseStatus
        }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
        cell.identifier = column.identifier
        if cell.textField == nil {
            let label = NSTextField(labelWithString: ""); label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(label); cell.textField = label
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        }
        cell.textField?.stringValue = text
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { selectKey() }
    private func selectKey() {
        importButton.isEnabled = row?.supported == true && !busy
        removeButton.isEnabled = selected != nil && !busy
        copyButton.isEnabled = row?.publicKey.isEmpty == false
        publicKey.stringValue = row.map { row in
            let fingerprint = row.publicKey.isEmpty ? row.status : SSHAgentCredential(name: "key", publicKey: row.publicKey).fingerprint
            return "\(row.path)\n\(fingerprint)" + (selected.map { "\nScript capability gate: \($0.gateID)" } ?? "")
        } ?? "Select a key. Encrypted Ed25519 and ECDSA OpenSSH keys are supported."
        let id = selected?.gateID
        gateContainer.isHidden = row == nil
        if let row {
            let title = "Execution Control (\(row.displayName))"
            gateHeading.stringValue = title
            gateHeading.setAccessibilityLabel(title)
        }
        emptyPolicy.isHidden = id != nil
        gateMessage.isHidden = id != nil
        if let row, id == nil {
            gateMessage.stringValue = row.supported ? "Import this key’s passphrase to configure execution control." : row.status
        }
        guard gateID != id else { return }
        gate?.stopRefreshing()
        gate?.view.removeFromSuperview()
        gate = nil; gateID = id
        if let id {
            let gate = GitHubView(tool: id, peer: peer); self.gate = gate
            gateContent.addArrangedSubview(gate.view)
            gate.view.widthAnchor.constraint(equalTo: gateContent.widthAnchor).isActive = true
            gate.refresh()
        }
    }
    @objc private func copyPublic() {
        guard let key = row, !key.publicKey.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(key.publicKey, forType: .string)
    }
    @objc private func toggle() { submit(action: enabled.state == .on ? "enable" : "disable") }
    @objc private func remove() {
        guard let key = selected, let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Remove \(key.name)?"
        alert.informativeText = key.path == nil
            ? "Deletes this legacy private key from IrnBru. Make sure you have another copy. This cannot be undone."
            : "Removes the saved passphrase and this key’s enrollment. The private-key file stays in ~/.ssh."
        alert.addButton(withTitle: "Remove"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] result in if result == .alertFirstButtonReturn { self?.submit(action: "remove", id: key.id) } }
    }
    @objc private func importPassphrase() {
        guard let key = row, key.supported, let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Import Passphrase"
        alert.informativeText = "\(key.path)\n\(SSHAgentCredential(name: "key", publicKey: key.publicKey).fingerprint)\n\nOnly the passphrase is saved. The private-key file remains unchanged."
        alert.addButton(withTitle: "Import Passphrase"); alert.addButton(withTitle: "Cancel")
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 520, height: 40))
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
        field.placeholderString = "Key passphrase"; field.setAccessibilityLabel("SSH key passphrase")
        alert.accessoryView = field; alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] result in
            defer { field.stringValue = "" }
            guard result == .alertFirstButtonReturn else { return }
            self?.submit(action: "passphrase", credential: field.stringValue, path: key.path, publicKey: key.publicKey)
        }
    }
    private func submit(action: String, id: String? = nil, credential: String? = nil, path: String? = nil, publicKey: String? = nil) {
        guard !busy, let state, let peer = peer(), let data = try? JSONEncoder().encode(SSHAgentEdit(generation: state.configuration.generation, action: action, id: id, credential: credential, path: path, publicKey: publicKey)) else { return }
        busy = true; enabled.isEnabled = false; selectKey(); message.stringValue = "Updating SSH Agent…"
        peer.changeSSH(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }; self.busy = false; self.enabled.isEnabled = true
            self.message.stringValue = error ?? "SSH Agent updated."; self.selectKey(); self.refresh()
        } }
    }
}

private extension SSHKeyRow {
    var displayName: String { URL(fileURLWithPath: path).lastPathComponent }
}
