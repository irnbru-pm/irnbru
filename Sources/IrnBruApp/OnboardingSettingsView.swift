import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class OnboardingSettingsView: NSStackView {
    static let touchIDTitle = "Require Touch ID for approvals"
    static let touchIDExplanation = "Confirm approvals with Touch ID when available on this Mac."
    let touchID = NSButton(checkboxWithTitle: OnboardingSettingsView.touchIDTitle, target: nil, action: nil)
    static let unlockedTitle = "Allow access while locked"
    static let unlockedExplanation = "After the first unlock, approved tools can use newly saved credentials while this Mac is locked."
    static let syncTitle = "Sync with iCloud Keychain"
    static let syncExplanation = "Sync new credentials across your Macs. Approval rules stay on this Mac."
    static let rememberTitle = "Remember matching approvals"
    static func rememberExplanation(_ duration: ApprovalDuration) -> String {
        "Each matching use by the same Hardened Tool and Verified Launcher restarts the \(duration.rawValue)-minute timer. Change the duration in General settings."
    }
    static let flashTitle = "Flash the menu bar icon on auto-approval"
    static let flashExplanation = "Each auto-approval briefly dims one face of the IrnBru icon, cycling through all three."
    let remember = NSButton(checkboxWithTitle: OnboardingSettingsView.rememberTitle, target: nil, action: nil)
    let flash = NSButton(checkboxWithTitle: OnboardingSettingsView.flashTitle, target: nil, action: nil)
    static let majorUpgradeTitle = "Defer new major upgrades"
    static let majorUpgradeExplanation = "The package filter and Upgrade All skip a new major version for two weeks or until a patch arrives. You can still upgrade it manually."
    let deferMajors = NSButton(checkboxWithTitle: OnboardingSettingsView.majorUpgradeTitle, target: nil, action: nil)
    let sync = NSButton(checkboxWithTitle: OnboardingSettingsView.syncTitle, target: nil, action: nil)
    let unlocked = NSButton(checkboxWithTitle: OnboardingSettingsView.unlockedTitle, target: nil, action: nil)
    private let current: KeychainDefaults

    init(current: KeychainDefaults, deferMajorUpgrades: Bool, touchIDUnavailableReason: String?) {
        self.current = current
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: 0))
        orientation = .vertical; alignment = .leading; spacing = 4
        edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        touchID.isEnabled = touchIDUnavailableReason == nil
        touchID.state = touchID.isEnabled ? .on : .off
        remember.state = current.rememberApprovals ? .on : .off
        flash.state = AppPreferences.flashAutomaticApprovals ? .on : .off
        sync.state = current.syncEnabled ? .on : .off
        unlocked.state = current.accessibleAfterFirstUnlock ? .on : .off
        deferMajors.state = deferMajorUpgrades ? .on : .off
        let options = [
            (touchID, touchIDUnavailableReason ?? Self.touchIDExplanation),
            (remember, Self.rememberExplanation(current.approvalDuration)),
            (flash, Self.flashExplanation),
            (sync, OnboardingSettingsView.syncExplanation),
            (unlocked, OnboardingSettingsView.unlockedExplanation),
            (deferMajors, Self.majorUpgradeExplanation)
        ]
        for (button, text) in options {
            addArrangedSubview(button)
            let note = GlossaryLabel(text, font: .systemFont(ofSize: NSFont.smallSystemFontSize), color: .secondaryLabelColor, indent: 22)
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
        next.rememberApprovals = remember.state == .on
        next.syncEnabled = sync.state == .on
        next.accessibleAfterFirstUnlock = unlocked.state == .on
        return next
    }
}
