import AppKit
import AV5Core
import AV5Authorization

@MainActor final class SSHView: NSObject {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private var state: SSHAgentSnapshot?
    private var timer: Timer?
    private var loading = false
    private var busy = false
    private let enabled = NSButton(checkboxWithTitle: "Enable SSH Agent", target: nil, action: nil)
    private let keyActions = NSPopUpButton(frame: .zero, pullsDown: true)
    private let keys = NSPopUpButton()
    private let emptyKeys = NSTextField(wrappingLabelWithString: "Add a key to start authenticating with Automic Vault.")
    private let publicKey = NSTextField(wrappingLabelWithString: "")
    private let socket = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gateContainer = NSStackView()
    private var gate: GitHubView?
    private var gateID: String?
    private var actions: [NSButton] = []
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 10
        gateContainer.orientation = .vertical; gateContainer.alignment = .leading
        enabled.target = self; enabled.action = #selector(toggle)
        keys.target = self; keys.action = #selector(selectKey); keys.setAccessibilityLabel("SSH credential")
        publicKey.isSelectable = true; socket.isSelectable = true
        let generate = NSButton(title: "Generate Key…", target: self, action: #selector(generate))
        let add = NSButton(title: "Import Private Key…", target: self, action: #selector(importKey))
        let rename = NSButton(title: "Rename…", target: self, action: #selector(rename))
        let remove = NSButton(title: "Remove…", target: self, action: #selector(remove))
        let copy = NSButton(title: "Copy Public Key", target: self, action: #selector(copyPublic))
        let addKey = NSPopUpButton(frame: .zero, pullsDown: true)
        addKey.addItem(withTitle: "Add Key…")
        for button in [generate, add] {
            let item = NSMenuItem(title: button.title, action: button.action, keyEquivalent: "")
            item.target = self; addKey.menu?.addItem(item)
        }
        keyActions.addItem(withTitle: "Manage Key…")
        for button in [rename, remove] {
            let item = NSMenuItem(title: button.title, action: button.action, keyEquivalent: "")
            item.target = self; keyActions.menu?.addItem(item)
        }
        actions = [generate, add, rename, remove, copy, addKey, keyActions]
        let note = NSTextField(wrappingLabelWithString: "Clients receive authentication signatures, never your private keys.")
        note.textColor = .secondaryLabelColor
        for item in [ToolLayout.section("Agent", [enabled, note]),
                     ToolLayout.section("Keys", [emptyKeys, NSStackView(views: [NSTextField(labelWithString: "Key:"), keys, copy]), NSStackView(views: [addKey, keyActions]), ToolLayout.disclosure("Public key and connection", [publicKey, socket])]),
                     ToolLayout.section("Authorization Gate", [gateContainer]), message] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    private var selected: SSHAgentCredential? { state?.configuration.credentials.first { $0.id == keys.selectedItem?.representedObject as? String } }
    private func refresh() {
        guard !loading, !busy, let peer = peer() else { return }
        loading = true
        peer.sshState { [weak self] data, error in Task { @MainActor in
            guard let self else { return }; self.loading = false
            guard let data, data.count <= 256 * 1024, let state = try? JSONDecoder().decode(SSHAgentSnapshot.self, from: data) else { self.message.stringValue = error ?? "SSH Agent unavailable."; return }
            let previous = self.selected?.id
            self.state = state; self.enabled.state = state.configuration.enabled ? .on : .off
            self.socket.stringValue = "Socket: \(state.socketPath)"
            self.keys.removeAllItems()
            for key in state.configuration.credentials { self.keys.addItem(withTitle: key.name); self.keys.lastItem?.representedObject = key.id }
            if let previous, let index = state.configuration.credentials.firstIndex(where: { $0.id == previous }) { self.keys.selectItem(at: index) }
            if let error = state.error { self.message.stringValue = error }
            self.selectKey()
        } }
    }
    @objc private func selectKey() {
        emptyKeys.isHidden = selected != nil
        keys.isEnabled = selected != nil
        publicKey.stringValue = selected.map { "\($0.fingerprint)\n\($0.publicKey)" } ?? "No SSH keys. Generate one or import an OpenSSH private key."
        keyActions.isEnabled = selected != nil && !busy
        for button in actions.prefix(5).suffix(3) { button.isEnabled = selected != nil && !busy }
        let id = selected?.gateID
        guard gateID != id else { return }
        gate?.stopRefreshing(); gate = nil; gateID = id
        for child in gateContainer.arrangedSubviews { gateContainer.removeArrangedSubview(child); child.removeFromSuperview() }
        if let id { let gate = GitHubView(tool: id, peer: peer); self.gate = gate; gateContainer.addArrangedSubview(gate.view); gate.view.widthAnchor.constraint(equalTo: gateContainer.widthAnchor).isActive = true }
    }
    @objc private func copyPublic() { guard let key = selected else { return }; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(key.publicKey, forType: .string) }
    @objc private func toggle() { submit(action: enabled.state == .on ? "enable" : "disable") }
    @objc private func generate() { askName(action: "generate") }
    @objc private func rename() { guard let key = selected else { return }; askName(action: "rename", id: key.id, initial: key.name) }
    @objc private func remove() {
        guard let key = selected, let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Remove \(key.name)?"
        alert.informativeText = "Removes this private key from AV5. This cannot be undone. Copies outside AV5 are unchanged."
        alert.addButton(withTitle: "Remove Key"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] result in if result == .alertFirstButtonReturn { self?.submit(action: "remove", id: key.id) } }
    }
    @objc private func importKey() {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.message = "Choose an Ed25519 or ECDSA OpenSSH private key. The original file is unchanged."
        panel.beginSheetModal(for: window) { [weak self] result in
            guard result == .OK, let url = panel.url else { return }
            do {
                let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
                let data = try handle.read(upToCount: 1024 * 1024 + 1) ?? Data()
                guard data.count <= 1024 * 1024, let key = String(data: data, encoding: .utf8) else { throw AuthorizationFailure("Invalid or oversized key file.") }
                // The open panel is still attached inside its completion handler.
                // Queue the next sheet through AppKit rather than dropping the action.
                let contents = key.trimmingCharacters(in: .whitespacesAndNewlines)
                guard contents.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else {
                    let error = NSAlert()
                    error.messageText = "Choose an OpenSSH private key"
                    error.informativeText = "A public key cannot create authentication signatures. Choose the private-key file (for example, id_ed25519 rather than id_ed25519.pub), or generate a new key in AV5."
                    error.addButton(withTitle: "OK")
                    error.beginSheetModal(for: window)
                    return
                }
                self?.askName(action: "import", initial: url.lastPathComponent, privateKey: key, followingFilePicker: true)
            } catch { self?.message.stringValue = error.localizedDescription }
        }
    }
    private func askName(action: String, id: String? = nil, initial: String = "", privateKey: String? = nil, followingFilePicker: Bool = false) {
        guard let window = view.window, followingFilePicker || window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = action == "rename" ? "Rename SSH key" : "Add SSH key"
        alert.informativeText = "The name is a label, not a restriction on where this key can authenticate."
        alert.addButton(withTitle: action == "rename" ? "Rename" : "Add Key"); alert.addButton(withTitle: "Cancel")
        let name = NSTextField(frame: NSRect(x: 0, y: privateKey == nil ? 0 : 36, width: 360, height: 28)); name.stringValue = initial
        name.placeholderString = "Key name"; name.setAccessibilityLabel("SSH key name")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: privateKey == nil ? 28 : 64)); fields.addSubview(name)
        let passphrase = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 28))
        passphrase.placeholderString = "Passphrase (if encrypted)"; passphrase.setAccessibilityLabel("SSH key passphrase")
        if privateKey != nil { fields.addSubview(passphrase); name.nextKeyView = passphrase }
        alert.accessoryView = fields; alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            let credential = privateKey.flatMap { key in
                (try? JSONSerialization.data(withJSONObject: ["private_key": key, "passphrase": passphrase.stringValue])).flatMap { String(data: $0, encoding: .utf8) }
            }
            passphrase.stringValue = ""
            self?.submit(action: action, id: id, name: name.stringValue, credential: credential)
        }
    }
    private func submit(action: String, id: String? = nil, name: String = "", credential: String? = nil) {
        guard !busy, let state, let peer = peer(), let data = try? JSONEncoder().encode(SSHAgentEdit(generation: state.configuration.generation, action: action, id: id, name: name, credential: credential)) else { return }
        busy = true; enabled.isEnabled = false; actions.forEach { $0.isEnabled = false }; message.stringValue = "Updating SSH Agent…"
        peer.changeSSH(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }; self.busy = false; self.enabled.isEnabled = true; self.actions.forEach { $0.isEnabled = true }
            self.message.stringValue = error ?? "SSH Agent updated."; self.refresh()
        } }
    }
}
