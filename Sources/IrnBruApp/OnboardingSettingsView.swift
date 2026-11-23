import AppKit
import IrnBruAuthorization

@MainActor final class OnboardingSettingsView: NSStackView {
    static let majorUpgradeTitle = "Defer new major upgrades"
    static let majorUpgradeExplanation = "The package filter and Upgrade All skip a new major version for two weeks or until a patch arrives. You can still upgrade it manually."
    let deferMajors = NSButton(checkboxWithTitle: OnboardingSettingsView.majorUpgradeTitle, target: nil, action: nil)
    let sync = NSButton(checkboxWithTitle: "Sync with iCloud Keychain", target: nil, action: nil)
    let unlocked = NSButton(checkboxWithTitle: "Allow access while locked", target: nil, action: nil)
    let ecosystem = NSButton(checkboxWithTitle: "Prefer ecosystem package managers", target: nil, action: nil)
    private let current: KeychainDefaults

    init(current: KeychainDefaults, delegate: Bool, deferMajorUpgrades: Bool) {
        self.current = current
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 0))
        orientation = .vertical; alignment = .leading; spacing = 4
        edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        sync.state = current.syncEnabled ? .on : .off
        unlocked.state = current.accessibleAfterFirstUnlock ? .on : .off
        self.ecosystem.state = delegate ? .on : .off
        deferMajors.state = deferMajorUpgrades ? .on : .off
        for (button, text) in [
            (sync, "Sync new credentials across your devices using iCloud Keychain."),
            (unlocked, "Keep new credentials available after the first unlock, even when this Mac is locked."),
            (self.ecosystem, "Use tools such as rustup, uv, and npm where supported."),
            (deferMajors, Self.majorUpgradeExplanation)
        ] {
            addArrangedSubview(button)
            let note = NSTextField(wrappingLabelWithString: text)
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            let paragraph = NSMutableParagraphStyle()
            paragraph.firstLineHeadIndent = 22
            paragraph.headIndent = 22
            note.attributedStringValue = NSAttributedString(string: text, attributes: [
                .paragraphStyle: paragraph, .font: note.font!, .foregroundColor: NSColor.secondaryLabelColor
            ])
            note.preferredMaxLayoutWidth = frame.width - edgeInsets.left - edgeInsets.right
            addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: widthAnchor, constant: -edgeInsets.left - edgeInsets.right).isActive = true
            setCustomSpacing(18, after: note)
        }
        setFrameSize(NSSize(width: frame.width, height: fittingSize.height))
    }
    required init?(coder: NSCoder) { nil }
    var configuration: KeychainDefaults {
        var next = current
        next.syncEnabled = sync.state == .on
        next.accessibleAfterFirstUnlock = unlocked.state == .on
        return next
    }
}
