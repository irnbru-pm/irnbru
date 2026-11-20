import AppKit
import IrnBruAuthorization

@MainActor final class OnboardingSettingsView: NSStackView {
    let sync = NSButton(checkboxWithTitle: "Sync with iCloud Keychain", target: nil, action: nil)
    let unlocked = NSButton(checkboxWithTitle: "Allow access while locked", target: nil, action: nil)
    let ecosystem = NSButton(checkboxWithTitle: "Prefer ecosystem package managers", target: nil, action: nil)
    private let current: KeychainDefaults

    init(current: KeychainDefaults, delegate: Bool) {
        self.current = current
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 220))
        orientation = .vertical; alignment = .leading; spacing = 8
        sync.state = current.syncEnabled ? .on : .off
        unlocked.state = current.accessibleAfterFirstUnlock ? .on : .off
        self.ecosystem.state = delegate ? .on : .off
        for (button, text) in [
            (sync, "Sync new secrets across your devices using iCloud Keychain."),
            (unlocked, "Keep new secrets available after the first unlock, even when this Mac is locked."),
            (self.ecosystem, "Use tools such as rustup, uv, and npm where supported. Coming soon; saved but not yet active.")
        ] {
            addArrangedSubview(button)
            let note = NSTextField(wrappingLabelWithString: text)
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
            setCustomSpacing(18, after: note)
        }
    }
    required init?(coder: NSCoder) { nil }
    var configuration: KeychainDefaults {
        var next = current
        next.syncEnabled = sync.state == .on
        next.accessibleAfterFirstUnlock = unlocked.state == .on
        return next
    }
}
