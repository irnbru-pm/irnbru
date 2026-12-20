import AppKit
import IrnBruAuthorization

@MainActor public final class GateEditor: NSObject {
    public let window: NSPanel
    private let policy: GateConfiguration
    private let tool: GatePolicyTool
    private let hint: GatePolicyHint?
    private var launcher: String?
    private let parents: [ApprovalLauncher]
    private let parentPicker = NSPopUpButton()
    private let identityIcon = NSImageView()
    private let identityName = NSTextField(wrappingLabelWithString: "")
    private let revealButton = NSButton()
    private let identityPath = NSTextField(labelWithString: "")
    private let overlap = NSTextField(wrappingLabelWithString: "Denial overrides overlapping allow levels.")
    private let onRemove: (() -> Void)?
    private let save: (GateEdit) -> Void
    private var rule: LauncherRule
    private var layout: NSStackView?
    private var requiredAccess: SecretGateProtection? {
        if case .allowThrough(let level) = hint { return level }
        return nil
    }
    private lazy var track = GatePolicyTrack(tool: tool, access: rule.access ?? .noAccess, denial: rule.denial, requiredAccess: requiredAccess) { [weak self] allow, boundary in
        guard let self else { return }
        let regions = GatePolicyRegions(tool: tool, protection: self.rule.access ?? .noAccess, denial: self.rule.denial)
        let change: GatePolicyChange = allow ? .access(regions.protection(at: boundary)) : .denial(regions.denial(at: boundary))
        self.rule = change.applying(to: self.rule)
        if self.updateTrack() { self.fit() }
    }

    public init(policy: GateConfiguration, launcher fixedLauncher: String? = nil, name: String = "",
         tool: GatePolicyTool = .gh, parents: [ApprovalLauncher] = [], hint: GatePolicyHint? = nil, onRemove: (() -> Void)? = nil, save: @escaping (GateEdit) -> Void) {
        let combined = !parents.isEmpty
        let launcher = parents.first?.requirement ?? fixedLauncher
        self.tool = tool; self.parents = parents; self.hint = hint
        self.onRemove = onRemove
        self.policy = policy; self.launcher = launcher; self.save = save
        rule = launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 330), styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.title = "\(tool.title) · Gate Settings"; window.isReleasedWhenClosed = false
        for parent in parents {
            let title = Self.displayName(parent)
            parentPicker.menu?.addItem(NSMenuItem(title: "\(title) (PID \(parent.pid))", action: nil, keyEquivalent: ""))
        }
        if combined { parentPicker.selectItem(at: 0) }
        parentPicker.target = self
        parentPicker.action = #selector(selectParent)
        parentPicker.setAccessibilityLabel("Verified parent")
        identityName.font = .systemFont(ofSize: 14, weight: .semibold)
        identityName.stringValue = launcher.map { launcherDisplayName($0, saved: name) } ?? "Default Policy"
        identityPath.font = .systemFont(ofSize: 11)
        identityPath.textColor = .secondaryLabelColor
        identityPath.lineBreakMode = .byTruncatingMiddle
        identityPath.maximumNumberOfLines = 1
        identityPath.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        identityPath.isSelectable = true
        identityIcon.widthAnchor.constraint(equalToConstant: 34).isActive = true
        identityIcon.heightAnchor.constraint(equalToConstant: 34).isActive = true
        identityIcon.setAccessibilityElement(false)
        let nameView: NSView = parents.count > 1 ? parentPicker : identityName
        revealButton.setButtonType(.momentaryChange)
        let folderSymbol = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
        revealButton.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?.withSymbolConfiguration(folderSymbol)
        revealButton.alternateImage = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?.withSymbolConfiguration(folderSymbol)
        revealButton.imagePosition = .imageOnly
        revealButton.isBordered = false
        revealButton.contentTintColor = .secondaryLabelColor
        revealButton.toolTip = "Open Enclosing Folder in Finder"
        revealButton.setAccessibilityLabel("Open Enclosing Folder in Finder")
        revealButton.target = self
        revealButton.action = #selector(revealInFinder)
        revealButton.isHidden = !combined
        revealButton.widthAnchor.constraint(equalToConstant: 16).isActive = true
        revealButton.heightAnchor.constraint(equalToConstant: 16).isActive = true
        let pathRow = NSStackView(views: [identityPath, revealButton])
        pathRow.alignment = .centerY
        pathRow.spacing = 4
        let labels = ApprovalLayout.stack([nameView, pathRow], spacing: 3)
        nameView.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        pathRow.widthAnchor.constraint(lessThanOrEqualTo: labels.widthAnchor).isActive = true
        pathRow.isHidden = !combined
        let identity = NSStackView(views: [identityIcon, labels])
        identity.alignment = .centerY
        identity.spacing = 9
        labels.widthAnchor.constraint(equalTo: identity.widthAnchor, constant: -43).isActive = true
        updateIdentity()
        let columns = GatePolicyTrack.columnHeadings(tool: tool)
        overlap.font = .systemFont(ofSize: 11)
        overlap.textColor = .secondaryLabelColor
        let controls = ApprovalLayout.stack([columns, track, overlap], spacing: 2)
        columns.widthAnchor.constraint(equalTo: controls.widthAnchor, constant: -22).isActive = true
        controls.alignment = .centerX
        ApprovalLayout.fill([track, overlap], in: controls)
        updateTrack()

        let confirm = NSButton(title: combined ? "Save Settings and Approve" : "Save Settings", target: self, action: #selector(commit))
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        var views: [NSView] = [ApprovalLayout.title("\(tool.title) Gate"), identity, controls]
        if let hint {
            let message: String
            switch hint {
            case .allowThrough(let level):
                message = "Current operation: " + GatePolicyRegions.title(level, tool: tool) + " — both handles must reach or pass the orange marker for this rule to allow future requests automatically."
            case .unknown:
                message = "Unclassified operations cannot be allowed automatically."
            case .credentialChange:
                message = "Saving or deleting credentials always requires approval."
            }
            let guide = NSTextField(wrappingLabelWithString: message)
            guide.font = .systemFont(ofSize: 11)
            guide.textColor = .secondaryLabelColor
            controls.addArrangedSubview(guide)
            ApprovalLayout.fill([guide], in: controls)
        }
        if combined {
            let disclosure = NSTextField(wrappingLabelWithString: "Saves this Launcher’s rule and approves this pending request once, even when the rule requires future approval.")
            views.append(disclosure)
        }
        let summary = ApprovalLayout.stack(views, spacing: 12)
        ApprovalLayout.fill(views, in: summary)
        var leading = [cancel]
        if onRemove != nil {
            let remove = NSButton(title: "Remove Launcher…", target: self, action: #selector(removeLauncher))
            remove.hasDestructiveAction = true
            remove.contentTintColor = .systemRed
            leading.insert(remove, at: 0)
        }
        ApprovalLayout.style(window)
        let actions = ApprovalLayout.actions(leading: leading, trailing: [confirm])
        let sections = [summary, ApprovalLayout.divider(), actions]
        let stack = ApprovalLayout.stack(sections)
        ApprovalLayout.install(stack, in: window.contentView!, showsBrand: false)
        ApprovalLayout.fill(sections, in: stack)
        layout = stack
        fit()
    }

    private func fit() {
        guard let layout, !(layout.arrangedSubviews.first is NSScrollView) else { return }
        ApprovalLayout.fit(layout, in: window, maxHeight: (window.screen?.visibleFrame.height ?? NSScreen.main?.visibleFrame.height ?? 700) - 32, showsBrand: false)
    }

    private static func displayName(_ parent: ApprovalLauncher) -> String {
        if let bundle = parent.bundlePath { return URL(fileURLWithPath: bundle).deletingPathExtension().lastPathComponent }
        return parent.name.isEmpty ? launcherDisplayName(parent.requirement, saved: nil) : parent.name
    }

    private var selectedParent: ApprovalLauncher? {
        parents.indices.contains(parentPicker.indexOfSelectedItem) ? parents[parentPicker.indexOfSelectedItem] : nil
    }

    package var launcherFolder: String? {
        selectedParent.map { URL(fileURLWithPath: $0.path, isDirectory: false).deletingLastPathComponent().path }
    }

    @objc private func revealInFinder() {
        guard let folder = launcherFolder else { return }
        // Open the containing directory without asking Finder to select the protected app bundle.
        if !NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder) {
            NSSound.beep()
        }
    }

    private func updateIdentity() {
        let parent = selectedParent
        if let parent { identityName.stringValue = Self.displayName(parent) }
        let path = parent?.path
        identityPath.stringValue = path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? ""
        identityPath.toolTip = path
        identityPath.isHidden = path == nil
        if let bundlePath = parent?.bundlePath, let bundle = Bundle(path: bundlePath),
           let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           let url = bundle.url(forResource: name, withExtension: name.hasSuffix(".icns") ? nil : "icns"),
           let image = NSImage(contentsOf: url) {
            identityIcon.image = image
        } else if let iconPath = parent?.bundlePath ?? path, FileManager.default.fileExists(atPath: iconPath) {
            identityIcon.image = NSWorkspace.shared.icon(forFile: iconPath)
        } else {
            identityIcon.image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
        }
    }

    @objc private func selectParent() {
        guard parents.indices.contains(parentPicker.indexOfSelectedItem) else { return }
        launcher = parents[parentPicker.indexOfSelectedItem].requirement
        rule = launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
        updateIdentity()
        updateTrack()
        fit()
    }

    @discardableResult private func updateTrack() -> Bool {
        let regions = GatePolicyRegions(tool: tool, protection: rule.access ?? .noAccess, denial: rule.denial)
        track.update(access: rule.access ?? .noAccess, denial: rule.denial)
        let hidden = regions.allowEnd <= regions.denyStart
        let changed = overlap.isHidden != hidden
        overlap.isHidden = hidden
        return changed
    }

    public func dismiss() { window.sheetParent?.endSheet(window); window.orderOut(nil) }
    @objc private func removeLauncher() {
        dismiss()
        onRemove?()
    }
    @objc private func cancel() { dismiss() }
    @objc private func commit() {
        var rule = rule
        rule.access = rule.access ?? .noAccess
        let edit = GateEdit(revision: policy.revision, launcher: launcher, rule: rule)
        let previous = launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
        let scope = parentPicker.titleOfSelectedItem ?? launcher ?? "Default Policy"
        let changes = GatePolicyRegions.addedAuthority(tool: tool, from: previous, to: edit.rule)
        let summary = changes.isEmpty ? [] : [([scope] + changes).joined(separator: "\n")]
        GatePolicyRegions.confirmExpansion(summary, tool: tool, in: window, approvesRequest: !parents.isEmpty) { [weak self] in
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
