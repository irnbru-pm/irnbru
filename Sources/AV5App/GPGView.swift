import AppKit
import AV5Core
import AV5Authorization

@MainActor final class GPGView: NSObject {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private var state: GPGSnapshot?
    private var busy = false
    private var loading = false
    private var timer: Timer?
    private let slot = NSPopUpButton()
    private let launchers = NSPopUpButton()
    private let alternate = NSButton(checkboxWithTitle: "Use alternate signing key for this Verified Launcher", target: nil, action: nil)
    private let copy = NSButton(title: "Copy Public Key", target: nil, action: nil)
    private let launcherOptions = NSStackView()
    private let launcherEmpty = NSTextField(wrappingLabelWithString: "Verified Launchers appear here after requesting a signature.")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gate: GitHubView
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; gate = GitHubView(tool: "gpg", peer: peer); super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 10
        slot.addItems(withTitles: ["Default key", "Alternate key"]); slot.setAccessibilityLabel("GPG credential")
        slot.target = self; slot.action = #selector(selection)
        launchers.setAccessibilityLabel("GPG Verified Launcher"); launchers.target = self; launchers.action = #selector(selection)
        alternate.target = self; alternate.action = #selector(selectAlternate)
        let generate = NSButton(title: "Generate Signing Key…", target: self, action: #selector(generateKey))
        let add = NSButton(title: "Import Private Key…", target: self, action: #selector(importKey))
        copy.target = self; copy.action = #selector(copyPublic); copy.isEnabled = false
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/Automic Vault 5 Helper.app/Contents/MacOS/av-gpg").path
        let command = NSTextField(wrappingLabelWithString: "Git signing program: \(path)"); command.isSelectable = true
        let note = NSTextField(wrappingLabelWithString: "Git receives a detached signature, never the private key. Configure gpg.program explicitly in the repositories you want to use with AV5. Your current Git configuration is unchanged.")
        let selectorNote = NSTextField(wrappingLabelWithString: "An alternate-key rule selects that credential; it does not approve signing. A missing alternate key never falls back to the default.")
        launcherOptions.orientation = .vertical; launcherOptions.alignment = .leading; launcherOptions.spacing = 10
        for item in [NSStackView(views: [NSTextField(labelWithString: "Verified Launcher:"), launchers]), alternate] { launcherOptions.addArrangedSubview(item) }
        for item in [ToolLayout.section("Signing key", [NSStackView(views: [NSTextField(labelWithString: "Key:"), slot]), status, NSStackView(views: [generate, add, copy])]),
                     ToolLayout.section("Authorization Gate", [gate.view]),
                     ToolLayout.section("Configuration", [ToolLayout.disclosure("Git setup", [note, command]), ToolLayout.disclosure("Alternate key rules", [selectorNote, launcherEmpty, launcherOptions])]), message] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    private var key: String { slot.indexOfSelectedItem == 1 ? "AV_GPG_AGENT_PRIVATE_KEY" : "AV_GPG_PRIVATE_KEY" }
    private func refresh() {
        guard !loading, !busy, let peer = peer() else { return }; loading = true
        peer.gpgState { [weak self] data, error in Task { @MainActor in
            guard let self else { return }; self.loading = false
            guard let data, data.count <= 2 * 1024 * 1024, let state = try? JSONDecoder().decode(GPGSnapshot.self, from: data) else { self.message.stringValue = error ?? "GPG signing unavailable."; return }
            let previous = self.launchers.selectedItem?.representedObject as? String
            self.state = state; self.launchers.removeAllItems()
            for requirement in Set(state.launchers.keys).union(state.configuration.alternateLaunchers).sorted() {
                self.launchers.addItem(withTitle: state.launchers[requirement] ?? requirement)
                self.launchers.lastItem?.representedObject = requirement
                if requirement == previous { self.launchers.selectItem(at: self.launchers.numberOfItems - 1) }
            }
            if let error = state.error { self.message.stringValue = error }
            self.selection()
        } }
    }
    @objc private func selection() {
        status.stringValue = state?.configuration.publicKeys[key] == nil ? "No key in this slot." : "Signing key stored in AV5. Copy its public key to register it with GitHub or another verifier."
        copy.isEnabled = state?.configuration.publicKeys[key] != nil && !busy
        launcherOptions.isHidden = launchers.numberOfItems == 0
        launcherEmpty.isHidden = launchers.numberOfItems != 0
        let launcher = launchers.selectedItem?.representedObject as? String
        alternate.isEnabled = launcher != nil && !busy
        alternate.state = launcher.map { state?.configuration.alternateLaunchers.contains($0) == true } == true ? .on : .off
    }
    @objc private func copyPublic() {
        guard let value = state?.configuration.publicKeys[key] else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string)
    }
    @objc private func selectAlternate() {
        guard let launcher = launchers.selectedItem?.representedObject as? String else { return }
        submit(action: "launcher", alternate: alternate.state == .on, launcher: launcher)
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
        let selectedAlternate = slot.indexOfSelectedItem == 1
        let alert = NSAlert(); alert.messageText = "\(credential == nil ? "Generate" : "Import") \(selectedAlternate ? "alternate" : "default") signing key?"
        alert.informativeText = "Replaces any key in this slot. AV5 does not export private keys; keep an independent backup of imported keys."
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
            self?.submit(action: credential == nil ? "generate" : "import", alternate: selectedAlternate, name: name.stringValue, email: email.stringValue, credential: credential.map { GPGCredential(privateKey: $0, passphrase: passphrase.stringValue) })
        }
    }
    private func submit(action: String, alternate: Bool, name: String = "", email: String = "", credential: GPGCredential? = nil, launcher: String? = nil) {
        guard !busy, let state, let peer = peer(), let data = try? JSONEncoder().encode(GPGEdit(generation: state.configuration.generation, action: action, alternate: alternate, name: name, email: email, credential: credential, launcher: launcher)) else { return }
        busy = true; message.stringValue = "Updating GPG signing…"
        peer.changeGPG(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }; self.busy = false; self.message.stringValue = error ?? "GPG signing updated."; self.refresh()
        } }
    }
}
