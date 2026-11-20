import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class GPGView: NSObject {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private var state: GPGSnapshot?
    private var busy = false
    private var loading = false
    private var timer: Timer?
    private let slot = NSPopUpButton()
    private let launchers = NSPopUpButton()
    private let assignedKey = NSPopUpButton()
    private let copy = NSButton(title: "Copy Public Key", target: nil, action: nil)
    private let launcherOptions = NSStackView()
    private let launcherEmpty = NSTextField(wrappingLabelWithString: "Verified Launchers appear here after requesting a signature.")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let gate: GitHubView
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; gate = GitHubView(tool: "gpg", peer: peer); super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 10
        slot.setAccessibilityLabel("GPG credential")
        slot.target = self; slot.action = #selector(selectKey)
        launchers.setAccessibilityLabel("GPG Verified Launcher"); launchers.target = self; launchers.action = #selector(selection)
        assignedKey.setAccessibilityLabel("Assigned signing key"); assignedKey.target = self; assignedKey.action = #selector(assignKey)
        let generate = NSButton(title: "Generate Signing Key…", target: self, action: #selector(generateKey))
        let add = NSButton(title: "Import Private Key…", target: self, action: #selector(importKey))
        copy.target = self; copy.action = #selector(copyPublic); copy.isEnabled = false
        let path = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/bru-gpg").path
        let command = NSTextField(wrappingLabelWithString: "Git signing program: \(path)"); command.isSelectable = true
        let note = NSTextField(wrappingLabelWithString: "Git receives a detached signature, never the private key. Configure gpg.program explicitly in the repositories you want to use with IrnBru. Your current Git configuration is unchanged.")
        let selectorNote = NSTextField(wrappingLabelWithString: "Verified Launchers use the first signing key unless you assign another. Signing approval applies to every key.")
        launcherOptions.orientation = .vertical; launcherOptions.alignment = .leading; launcherOptions.spacing = 10
        for item in [NSStackView(views: [NSTextField(labelWithString: "Verified Launcher:"), launchers]), NSStackView(views: [NSTextField(labelWithString: "Signing key:"), assignedKey])] { launcherOptions.addArrangedSubview(item) }
        for item in [ToolLayout.section("Signing key", [NSStackView(views: [NSTextField(labelWithString: "Key:"), slot]), status, NSStackView(views: [generate, add, copy])]),
                     gate.view,
                     ToolLayout.section("Configuration", [ToolLayout.disclosure("Git setup", [note, command]), ToolLayout.disclosure("Launcher key assignments", [selectorNote, launcherEmpty, launcherOptions])]), message] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    private var key: String { GPGConfiguration.account(slot.selectedTag()) }
    private func title(for number: Int) -> String { number == 1 ? "Key 1 (default)" : "Key \(number)" }
    private func refresh() {
        guard !loading, !busy, let peer = peer() else { return }; loading = true
        peer.gpgState(max(1, slot.selectedTag())) { [weak self] data, error in Task { @MainActor in
            guard let self else { return }; self.loading = false
            guard let data, data.count <= 2 * 1024 * 1024, let state = try? JSONDecoder().decode(GPGSnapshot.self, from: data) else { self.message.stringValue = error ?? "GPG signing unavailable."; return }
            let previous = self.launchers.selectedItem?.representedObject as? String
            if self.state?.configuration.generation != state.configuration.generation {
                let selected = self.slot.selectedTag()
                self.slot.removeAllItems()
                self.assignedKey.removeAllItems()
                for index in 0..<state.configuration.keyCount {
                    let number = index + 1
                    for picker in [self.slot, self.assignedKey] {
                        picker.addItem(withTitle: self.title(for: number))
                        picker.lastItem?.tag = number
                    }
                }
                self.slot.addItem(withTitle: state.configuration.keyCount == 0 ? self.title(for: 1) : "New signing key…")
                self.slot.lastItem?.tag = state.configuration.keyCount + 1
                self.slot.selectItem(withTag: max(1, selected))
            }
            self.state = state; self.launchers.removeAllItems()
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
    @objc private func selectKey() { selection(); refresh() }
    @objc private func selection() {
        if slot.selectedTag() > (state?.configuration.keyCount ?? 0) {
            status.stringValue = "Generate or import a signing key."
        } else if state?.configuration.publicKeys[key] != nil {
            status.stringValue = "Signing key stored in IrnBru. Copy its public key to register it with GitHub or another verifier."
        } else {
            status.stringValue = "Public key unavailable."
        }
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
        guard let state, slot.selectedItem != nil else { return }
        let number = slot.selectedTag()
        let alert = NSAlert(); alert.messageText = "\(credential == nil ? "Generate" : "Import") signing key \(number)?"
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
