import AppKit
import IrnBruAuthorization

@MainActor public final class GateEditor: NSObject {
    public let window: NSPanel
    private let access = NSPopUpButton()
    private let denial = NSPopUpButton()
    private let policy: GateConfiguration
    private var launcher: String?
    private let parentPicker = NSPopUpButton()
    private let onRemove: (() -> Void)?
    private let save: (GateEdit) -> Void
    private let accessValues: [SecretGateProtection?]
    private let denialValues: [SecretGateProtection?]
    private let tool: CredentialTool

    public init(policy: GateConfiguration, launcher fixedLauncher: String? = nil, name: String = "",
         tool: CredentialTool = .gh, parents: [ApprovalLauncher] = [], signingKey: GPGApprovalKeyPicker? = nil, onRemove: (() -> Void)? = nil, save: @escaping (GateEdit) -> Void) {
        let combined = !parents.isEmpty
        let launcher = parents.first?.requirement ?? fixedLauncher
        self.onRemove = onRemove
        self.tool = tool; self.policy = policy; self.launcher = launcher; self.save = save
        denialValues = (tool == .ssh || tool == .gpg) ? [nil, .noAccess] : [nil] + GateConfiguration.levels.map(Optional.some) + [.unknownOnly]
        accessValues = (launcher == nil ? [] : [nil]) + (tool == .ssh ? [.noAccess, .fullExceptSecretDumps] : tool == .gpg ? [.noAccess, .readOnlyAndLocalWrites] : GateConfiguration.levels).map(Optional.some)
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = "\(tool.title) · Gate Settings"; window.isReleasedWhenClosed = false
        access.addItems(withTitles: accessValues.map {  $0.map { tool == .ssh && $0 == .fullExceptSecretDumps ? "Allow Authentication" : tool == .gpg && $0 == .readOnlyAndLocalWrites ? "Allow Signing" : $0.title } ?? "Inherit default" })
        access.setAccessibilityLabel("Automatic access")
        denial.addItems(withTitles: denialValues.map { $0.map(Self.denialTitle) ?? "No explicit denial" })
        denial.setAccessibilityLabel("Denied operations")
        loadRule()
        let heading = NSTextField(wrappingLabelWithString: launcher == nil ? "Default policy for \(tool.title)" : "Rule for \(name)")
        if combined {
            heading.stringValue = "Rule for verified parent"
            for parent in parents {
                let item = NSMenuItem(title: "\(parent.name) (PID \(parent.pid))", action: nil, keyEquivalent: "")
                item.representedObject = parent.requirement
                parentPicker.menu?.addItem(item)
            }
            parentPicker.selectItem(at: 0)
            parentPicker.target = self
            parentPicker.action = #selector(selectParent)
            parentPicker.setAccessibilityLabel("Verified parent")
        }
        heading.font = .boldSystemFont(ofSize: 15)
        let confirm = NSButton(title: combined ? "Save Settings and Approve" : "Save Settings", target: self, action: #selector(commit))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        var views: [NSView] = [heading, NSTextField(labelWithString: "Automatic access"), access, NSTextField(labelWithString: "Explicit denial"), denial]
        if combined { views.insert(parentPicker, at: 1) }
        if combined, let signingKey, !signingKey.isHidden {
            views.append(signingKey)
            views.append(NSTextField(wrappingLabelWithString: "This key signs the pending request once. The saved access rule applies to this launcher across all signing keys. Future requests use the launcher's assigned key."))
        } else if combined { views.append(NSTextField(wrappingLabelWithString: "Saves this Launcher's rule and approves this pending request once, even when the rule requires future approval.")) }
        let buttons = NSStackView(views: [cancel, confirm])
        if onRemove != nil {
            let remove = NSButton(title: "Remove Launcher…", target: self, action: #selector(removeLauncher))
            buttons.insertArrangedSubview(remove, at: 0)
            buttons.insertArrangedSubview(NSView(), at: 1)
        }
        views.append(buttons)
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        if onRemove != nil { buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20), stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -20)])
        window.setContentSize(NSSize(width: 540, height: combined ? (signingKey?.isHidden == false ? 410 : 360) : 260))
    }
    @objc private func selectParent() {
        guard let requirement = parentPicker.selectedItem?.representedObject as? String else { return }
        launcher = requirement
        loadRule()
    }
    private func loadRule() {
        let rule = launcher.flatMap { policy.launchers[$0] } ?? LauncherRule(access: launcher == nil ? policy.defaultAccess : nil,
            denial: launcher == nil ? policy.defaultDenial : nil, runtime: .hardened)
        access.selectItem(at: accessValues.firstIndex(of: rule.access) ?? 0)
        denial.selectItem(at: denialValues.firstIndex(of: rule.denial) ?? 0)
    }
    private static func denialTitle(_ level: SecretGateProtection) -> String {
        switch level {
        case .noAccess, .readOnly: "Deny all operations"
        case .readOnlyAndLocalWrites: "Deny local writes and above"
        case .fullExceptSecretDumps: "Deny writes and above"
        case .fullIncludingSecretDumps: "Deny elevated use and disclosure"
        default: "Deny unknown operations"
        }
    }
    public func dismiss() { window.sheetParent?.endSheet(window); window.orderOut(nil) }
    @objc private func removeLauncher() {
        dismiss()
        onRemove?()
    }
    @objc private func cancel() { dismiss() }
    @objc private func commit() {
        let edit = GateEdit(revision: policy.revision, launcher: launcher,
            rule: LauncherRule(access: accessValues[access.indexOfSelectedItem], denial: denialValues[denial.indexOfSelectedItem],
                runtime: policy.launchers[launcher ?? ""]?.runtime ?? .hardened))
        dismiss(); save(edit)
    }
}
