import AppKit
import IrnBruAuthorization

@MainActor public final class GPGApprovalKeyPicker: NSStackView {
    private let picker = NSPopUpButton()
    private var requestID: UUID?
    public var selectedSlot: Int? { picker.selectedItem?.tag }

    public init() {
        super.init(frame: .zero)
        picker.setAccessibilityLabel("Signing key")
        addArrangedSubview(NSTextField(labelWithString: "Signing key:"))
        addArrangedSubview(picker)
        isHidden = true
    }
    public convenience init(request: ApprovalSummary, selectedSlot: Int?) {
        self.init()
        show(request)
        if let selectedSlot { picker.selectItem(withTag: selectedSlot) }
    }
    required init?(coder: NSCoder) { nil }

    public func show(_ request: ApprovalSummary?) {
        guard requestID != request?.id else { return }
        requestID = request?.id
        picker.removeAllItems()
        guard let request, let names = request.gpgKeys, !names.isEmpty else { isHidden = true; return }
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        for (index, name) in names.enumerated() {
            let slot = index + 1
            let title = counts[name] == 1 ? name : "\(name) (Key \(slot))"
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.tag = slot
            picker.menu?.addItem(item)
        }
        picker.selectItem(withTag: GPGConfiguration.slot(forAccount: request.credential) ?? 1)
        isHidden = false
    }
}
