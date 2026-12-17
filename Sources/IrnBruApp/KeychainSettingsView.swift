import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class KeychainSettingsView: NSObject {
    let view = NSStackView()
    let remember = NSButton(checkboxWithTitle: OnboardingSettingsView.rememberTitle, target: nil, action: nil)
    let approvalSettings = NSStackView()
    let duration = NSPopUpButton()
    private let sync = NSButton(checkboxWithTitle: "Sync new credentials with iCloud Keychain", target: nil, action: nil)
    private let unlocked = NSButton(checkboxWithTitle: "Allow access while locked after the first unlock", target: nil, action: nil)
    let status = SetupStatusField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    private var snapshot: KeychainDefaults?
    private var request = UUID()
    private var busy = false
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        duration.addItems(withTitles: ApprovalDuration.allCases.map(\.label))
        duration.selectItem(withTitle: ApprovalDuration.standard.label)
        duration.setAccessibilityLabel("Remember matching approvals for")
        duration.target = self; duration.action = #selector(change); duration.isEnabled = false
        let row = NSStackView(views: [remember, duration])
        row.alignment = .centerY
        let note = NSTextField(wrappingLabelWithString: "Each successful matching use restarts the timer. Changing this setting ends open approval windows.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize); note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 390
        approvalSettings.orientation = .vertical; approvalSettings.alignment = .leading; approvalSettings.spacing = 4
        approvalSettings.addArrangedSubview(row); approvalSettings.addArrangedSubview(note)
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        for button in [remember, sync, unlocked] {
            button.target = self; button.action = #selector(change)
            button.state = .on; button.isEnabled = false
            if button !== remember { view.addArrangedSubview(button) }
        }
        let credentialNote = NSTextField(wrappingLabelWithString: "Applies only to newly created credentials. Changing these settings does not affect existing Keychain items.")
        credentialNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize); credentialNote.textColor = .secondaryLabelColor
        view.addArrangedSubview(credentialNote); view.addArrangedSubview(status)
    }
    func invalidate() {
        request = UUID(); snapshot = nil; busy = false
        remember.isEnabled = false; duration.isEnabled = false; sync.isEnabled = false; unlocked.isEnabled = false
    }
    func refresh() {
        guard !busy, let peer = peer() else { return }
        let id = UUID(); request = id; busy = true
        peer.keychainDefaults { [weak self] data, _, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.busy = false
                if let data, data.count <= 4096, let snapshot = try? JSONDecoder().decode(KeychainDefaults.self, from: data) {
                    self.apply(snapshot)
                } else { self.status.reportError(error ?? "Keychain defaults unavailable.") }
            }
        }
    }
    func apply(_ snapshot: KeychainDefaults) {
        self.snapshot = snapshot
        duration.selectItem(withTitle: snapshot.approvalDuration.label)
        duration.isEnabled = snapshot.rememberApprovals
        remember.isEnabled = true
        remember.state = snapshot.rememberApprovals ? .on : .off
        sync.state = snapshot.syncEnabled ? .on : .off
        unlocked.state = snapshot.accessibleAfterFirstUnlock ? .on : .off
        sync.isEnabled = true; unlocked.isEnabled = true
    }

    var configuration: KeychainDefaults? {
        guard var next = snapshot, ApprovalDuration.allCases.indices.contains(duration.indexOfSelectedItem) else { return nil }
        next.approvalDuration = ApprovalDuration.allCases[duration.indexOfSelectedItem]
        next.rememberApprovals = remember.state == .on
        next.syncEnabled = sync.state == .on
        next.accessibleAfterFirstUnlock = unlocked.state == .on
        return next
    }

    @objc private func change() {
        guard !busy, let next = configuration, let peer = peer() else { return }
        guard let data = try? JSONEncoder().encode(next) else { return }
        let id = UUID(); request = id; busy = true
        remember.isEnabled = false; duration.isEnabled = false; sync.isEnabled = false; unlocked.isEnabled = false; status.stringValue = "Saving…"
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
