import AppKit
import IrnBruAuthorization

@MainActor public final class GateEditor: NSObject {
    public let window: NSPanel
    private let access = NSPopUpButton()
    private let denial = NSPopUpButton()
    private let policy: GateConfiguration
    private let tool: GatePolicyTool
    private var launcher: String?
    private let parentPicker = NSPopUpButton()
    private let onRemove: (() -> Void)?
    private let save: (GateEdit) -> Void
    private let accessValues: [SecretGateProtection]
    private let denialValues: [SecretGateProtection?]

    public init(policy: GateConfiguration, launcher fixedLauncher: String? = nil, name: String = "",
         tool: GatePolicyTool = .gh, parents: [ApprovalLauncher] = [], onRemove: (() -> Void)? = nil, save: @escaping (GateEdit) -> Void) {
        let combined = !parents.isEmpty
        let launcher = parents.first?.requirement ?? fixedLauncher
        self.tool = tool
        self.onRemove = onRemove
        self.policy = policy; self.launcher = launcher; self.save = save
        denialValues = tool == .ssh ? [nil, .noAccess, .fullExceptSecretDumps, .fullIncludingSecretDumps] : [nil] + GateConfiguration.levels.map(Optional.some) + [.unknownOnly]
        accessValues = tool == .ssh ? [.noAccess] + GateConfiguration.sshLevels : GateConfiguration.levels
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 540, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = "\(tool.title) · Gate Settings"; window.isReleasedWhenClosed = false
        access.addItems(withTitles: accessValues.map { tool == .ssh ? GatePolicyRegions.title($0, tool: .ssh) : $0.title })
        access.setAccessibilityLabel("Automatic access")
        denial.addItems(withTitles: denialValues.map { $0.map { level in
            if tool == .ssh, level != .noAccess { return "Deny from " + GatePolicyRegions.title(level, tool: .ssh) }
            return Self.denialTitle(level)
        } ?? "No explicit denial" })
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
        let fields = NSGridView(views: [
            [NSTextField(labelWithString: "Automatic access"), access],
            [NSTextField(labelWithString: "Explicit denial"), denial]
        ])
        fields.xPlacement = .leading
        fields.yPlacement = .center
        fields.columnSpacing = 12
        fields.rowSpacing = 8
        var views: [NSView] = [heading, fields]
        if combined { views.insert(parentPicker, at: 1) }
        if combined {
            ApprovalLayout.style(window)
            views[0] = ApprovalLayout.title(heading.stringValue)
            let disclosure = NSTextField(wrappingLabelWithString: "Saves this Launcher’s rule and approves this pending request once, even when the rule requires future approval.")
            let summary = ApprovalLayout.stack(views + [disclosure])
            disclosure.widthAnchor.constraint(equalTo: summary.widthAnchor).isActive = true
            let actions = ApprovalLayout.actions(leading: [cancel], trailing: [confirm])
            let sections = [ApprovalLayout.card(summary), ApprovalLayout.divider(), actions]
            let stack = ApprovalLayout.stack(sections)
            ApprovalLayout.install(stack, in: window.contentView!)
            ApprovalLayout.fill(sections, in: stack)
            window.setContentSize(NSSize(width: ApprovalLayout.reviewWidth, height: 200))
            ApprovalLayout.fit(stack, in: window, maxHeight: (NSScreen.main?.visibleFrame.height ?? 700) - 32)
            return
        }
        let buttons = NSStackView(views: [cancel, confirm])
        if onRemove != nil {
            let remove = NSButton(title: "Remove Launcher…", target: self, action: #selector(removeLauncher))
            remove.hasDestructiveAction = true
            remove.contentTintColor = .systemRed
            buttons.insertArrangedSubview(remove, at: 0)
            buttons.insertArrangedSubview(NSView(), at: 1)
        }
        let contentBeforeButtons = views.last!
        views.append(buttons)
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 10
        stack.setCustomSpacing(20, after: contentBeforeButtons)
        if onRemove != nil { buttons.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20), stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20), stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20), stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -20)])
        window.setContentSize(NSSize(width: 540, height: 190))
    }
    @objc private func selectParent() {
        guard let requirement = parentPicker.selectedItem?.representedObject as? String else { return }
        launcher = requirement
        loadRule()
    }
    private func loadRule() {
        let rule = launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
        access.selectItem(at: accessValues.firstIndex(of: rule.access ?? .noAccess) ?? 0)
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
        let previous = launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
        let scope = parentPicker.titleOfSelectedItem ?? launcher ?? "Default Policy"
        let changes = GatePolicyRegions.addedAuthority(tool: tool, from: previous, to: edit.rule)
        let summary = changes.isEmpty ? [] : [([scope] + changes).joined(separator: "\n")]
        GatePolicyRegions.confirmExpansion(summary, tool: tool, in: window, approvesRequest: parentPicker.numberOfItems > 0) { [weak self] in
            self?.dismiss()
            self?.save(edit)
        }
    }
}

extension GatePolicyRegions {
    // Denial wins even if the saved automatic-access range overlaps it.
    package static func addedAuthority(tool: GatePolicyTool, from old: LauncherRule, to new: LauncherRule) -> [String] {
        func regions(_ rule: LauncherRule) -> GatePolicyRegions {
            GatePolicyRegions(tool: tool, protection: rule.access ?? .noAccess, denial: rule.denial)
        }
        let before = regions(old), after = regions(new)
        var automatic = [String](), review = [String]()
        for index in 0..<after.denyStart {
            let label = index < after.levels.count ? title(after.levels[index], tool: tool) : "Unknown"
            if index < after.allowEnd {
                if index >= min(before.allowEnd, before.denyStart) { automatic.append(label) }
            } else if index >= before.denyStart {
                review.append(label)
            }
        }
        var changes = [String]()
        if !automatic.isEmpty { changes.append("Allow automatically — " + automatic.joined(separator: ", ")) }
        if !review.isEmpty { changes.append("Ask instead of denying — " + review.joined(separator: ", ")) }
        return changes
    }

    @MainActor static func confirmExpansion(_ changes: [String], tool: GatePolicyTool, in window: NSWindow?, approvesRequest: Bool = false, save: @escaping () -> Void) {
        guard !changes.isEmpty else { save(); return }
        guard let window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Expand access for future \(tool.title) requests?"
        let details = changes.joined(separator: "\n\n")
        if changes.count > 3 || details.count > 500 {
            let scroll = NSTextView.scrollableTextView()
            scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 180)
            let text = scroll.documentView as! NSTextView
            text.isEditable = false
            text.font = .systemFont(ofSize: NSFont.systemFontSize)
            text.string = details
            text.setAccessibilityLabel("Changes to future requests")
            alert.accessoryView = scroll
        } else {
            alert.informativeText = details
        }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: approvesRequest ? "Save and Approve Once" : "Save Expanded Access")
        alert.beginSheetModal(for: window) { response in
            if response == .alertSecondButtonReturn { save() }
        }
    }
}
