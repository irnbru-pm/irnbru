import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class KeychainSettingsView: NSObject {
    let view = NSStackView()
    let remember = NSButton(checkboxWithTitle: OnboardingSettingsView.rememberTitle, target: nil, action: nil)
    private let sync = NSButton(checkboxWithTitle: "Sync new credentials with iCloud Keychain", target: nil, action: nil)
    private let unlocked = NSButton(checkboxWithTitle: "Allow access while locked after the first unlock", target: nil, action: nil)
    let status = SetupStatusField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    private var snapshot: KeychainDefaults?
    private var request = UUID()
    private var busy = false
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        for button in [remember, sync, unlocked] {
            button.target = self; button.action = #selector(change)
            button.state = .on; button.isEnabled = false
            if button !== remember { view.addArrangedSubview(button) }
        }
        let note = NSTextField(wrappingLabelWithString: "Applies only to newly created credentials. Changing these settings does not affect existing Keychain items.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize); note.textColor = .secondaryLabelColor
        view.addArrangedSubview(note); view.addArrangedSubview(status)
    }
    func invalidate() {
        request = UUID(); snapshot = nil; busy = false
        remember.isEnabled = false; sync.isEnabled = false; unlocked.isEnabled = false
    }
    func refresh() {
        guard !busy, let peer = peer() else { return }
        let id = UUID(); request = id; busy = true
        peer.keychainDefaults { [weak self] data, _, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.busy = false
                if let data, data.count <= 4096, let snapshot = try? JSONDecoder().decode(KeychainDefaults.self, from: data) {
                    self.snapshot = snapshot
                    self.remember.isEnabled = true
                    self.remember.state = snapshot.rememberApprovals ? .on : .off
                    self.sync.state = snapshot.syncEnabled ? .on : .off
                    self.unlocked.state = snapshot.accessibleAfterFirstUnlock ? .on : .off
                    self.sync.isEnabled = true; self.unlocked.isEnabled = true
                } else { self.status.reportError(error ?? "Keychain defaults unavailable.") }
            }
        }
    }
    @objc private func change() {
        guard !busy, var next = snapshot, let peer = peer() else { return }
        next.rememberApprovals = remember.state == .on
        next.syncEnabled = sync.state == .on
        next.accessibleAfterFirstUnlock = unlocked.state == .on
        guard let data = try? JSONEncoder().encode(next) else { return }
        let id = UUID(); request = id; busy = true
        remember.isEnabled = false; sync.isEnabled = false; unlocked.isEnabled = false; status.stringValue = "Saving…"
        peer.setKeychainDefaults(data, requireTouchID: false, approvalRevision: nil) { [weak self] error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.busy = false; self.status.stringValue = ""
                if let error { self.status.reportError(error) }
                self.refresh()
            }
        }
    }
}
