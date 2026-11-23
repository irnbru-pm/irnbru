import AppKit
import CoreImage.CIFilterBuiltins
import IrnBruAuthorization

@MainActor public final class GatePolicyTable: NSStackView {
    private struct Draft {
        let launcher: String?
        let change: GatePolicyChange
        var id: String { (launcher ?? "") + (isDenial ? ":deny" : ":allow") }
        var isDenial: Bool { if case .denial = change { true } else { false } }
    }
    private let tool: CredentialTool
    private let save: (GateEdit, @escaping @MainActor (String?) -> Void) -> Void
    private var snapshot: ApprovalSnapshot?
    public var visibleLauncherIDs: Set<String>? {
        didSet {
            guard oldValue != visibleLauncherIDs else { return }
            render()
            if reviewWindow != nil { renderReview() }
        }
    }
    private var drafts: [Draft] = []
    private var expected: GateConfiguration?
    private var busy = false
    private var reviewWindow: NSPanel?
    private var editor: GateEditor?
    private var message = ""
    private var focusBoundary: (String?, Bool)?
    private var actions: [() -> Void] = []

    public init(tool: CredentialTool, save: @escaping (GateEdit, @escaping @MainActor (String?) -> Void) -> Void) {
        self.tool = tool; self.save = save; super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 14
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public func dismiss() { closeReview(); editor?.dismiss(); editor = nil }
    public func update(_ value: ApprovalSnapshot) {
        guard snapshot?.policy != value.policy || snapshot?.launcherNames != value.launcherNames || snapshot?.listedLaunchers != value.listedLaunchers || snapshot?.launcherSettingsRevision != value.launcherSettingsRevision else { return }
        if let old = snapshot, old.policy.revision != value.policy.revision {
            if let expected, expected.defaultAccess == value.policy.defaultAccess,
               expected.defaultDenial == value.policy.defaultDenial, expected.launchers == value.policy.launchers,
               expected.requireTouchID == value.policy.requireTouchID {
                self.expected = nil; busy = false
            } else {
                drafts.removeAll(); expected = nil; busy = false
                message = "The gate changed. Review its current policy before making further changes."
            }
            editor?.dismiss(); editor = nil
        }
        snapshot = value; render()
        if reviewWindow != nil { renderReview() }
    }
    private func baseRule(_ launcher: String?) -> LauncherRule {
        guard let policy = snapshot?.policy else { return LauncherRule(access: .noAccess, runtime: .hardened) }
        return launcher.flatMap { policy.launchers[$0] } ?? LauncherRule(access: launcher == nil ? policy.defaultAccess : nil, denial: launcher == nil ? policy.defaultDenial : nil, runtime: .hardened)
    }
    private func effectiveRule(_ launcher: String?) -> LauncherRule {
        drafts.filter { $0.launcher == launcher }.reduce(baseRule(launcher)) { $1.change.applying(to: $0) }
    }
    private func name(_ launcher: String?) -> String {
        guard let launcher else { return visibleLauncherIDs == nil ? "Default Policy" : "Default Policy (all keys)" }
        let identifier = launcherBundleIdentifier(launcher)
        if let saved = snapshot?.launcherNames[launcher], !saved.isEmpty, saved != launcher, saved != identifier { return saved }
        if let identifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            return url.deletingPathExtension().lastPathComponent
        }
        return identifier ?? "Verified Launcher"
    }
    private func label(_ text: String, size: CGFloat = 11, bold: Bool = false, secondary: Bool = false) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        return label
    }
    private func vertical(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = spacing
        return stack
    }
    private func addFull(_ view: NSView, to stack: NSStackView) {
        stack.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    private func clear(_ stack: NSStackView) {
        for child in stack.arrangedSubviews { stack.removeArrangedSubview(child); child.removeFromSuperview() }
    }
    private func separator() -> NSView { let box = NSBox(); box.boxType = .separator; return box }
    private func button(_ title: String, action: @escaping () -> Void) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(invoke(_:)))
        button.tag = actions.count; actions.append(action); button.isEnabled = !busy
        return button
    }
    @objc private func invoke(_ sender: NSButton) { guard actions.indices.contains(sender.tag), !busy else { return }; actions[sender.tag]() }
    public static let draftItemIDs = ["RevertPolicyChanges", "ReviewPolicyChanges"].map(NSToolbarItem.Identifier.init(rawValue:))
    private lazy var draftItems = zip(Self.draftItemIDs, ["Revert", "Review Changes"]).map { id, title in
        let item = NSToolbarItem(itemIdentifier: id)
        item.title = title; item.label = title; item.isBordered = true
        item.target = self; item.action = id == Self.draftItemIDs.first ? #selector(revertDrafts) : #selector(openReview)
        item.autovalidates = false
        return item
    }
    public var draftToolbarItems: [NSToolbarItem] { drafts.isEmpty ? [] : draftItems }
    public static let draftToolbarChanged = Notification.Name("GatePolicyDraftToolbarChanged")

    private func notifyToolbar() {
        NotificationCenter.default.post(name: Self.draftToolbarChanged, object: self)
    }
    public override func viewDidHide() { super.viewDidHide(); notifyToolbar() }
    public override func viewDidUnhide() { super.viewDidUnhide(); notifyToolbar() }
    public override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); notifyToolbar() }

    @objc private func revertDrafts() {
        guard !busy else { return }
        drafts.removeAll()
        render()
    }
    private func render() {
        clear(self)
        actions.removeAll()
        guard let snapshot else { return }
        let table = vertical([], spacing: 0)
        let titles = GatePolicyRegions.levels(for: tool).map { GatePolicyRegions.title($0, tool: tool) } + ((tool == .gh || tool == .aws) ? ["Unknown"] : [])
        let columns = NSStackView(views: titles.map { label($0, secondary: true) }); columns.distribution = .fillEqually; columns.spacing = 0
        for case let item as NSTextField in columns.arrangedSubviews { item.alignment = .center }
        addFull(row(identity: label("Verified Launcher", secondary: true), controls: columns), to: table)
        let launchers = (visibleLauncherIDs.map { snapshot.policyLauncherIDs.intersection($0) } ?? snapshot.policyLauncherIDs).sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        for launcher in [nil] + launchers.map(Optional.some) {
            addFull(separator(), to: table)
            addFull(policyRow(launcher), to: table)
        }
        addFull(table, to: self)
        for item in draftToolbarItems { item.isEnabled = !busy }
        notifyToolbar()
        if !message.isEmpty { let error = label(message); error.textColor = .systemRed; addFull(error, to: self) }
        window?.recalculateKeyViewLoop()
        focusBoundary = nil
    }
    private func row(identity: NSView, controls: NSView) -> NSStackView {
        identity.widthAnchor.constraint(equalToConstant: 190).isActive = true
        let row = NSStackView(views: [identity, controls]); row.spacing = 16; row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        controls.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -206).isActive = true
        return row
    }
    private func actionButton(_ title: String, symbol: String, action: @escaping () -> Void) -> NSButton {
        let control = button(title, action: action)
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        control.imagePosition = .imageOnly
        control.controlSize = .small
        control.bezelStyle = .accessoryBarAction
        control.showsBorderOnlyWhileMouseInside = true
        control.toolTip = title
        control.setAccessibilityLabel(title)
        control.isEnabled = !busy && drafts.isEmpty
        return control
    }
    private func policyRow(_ launcher: String?) -> NSView {
        let rule = effectiveRule(launcher)
        let access = rule.access ?? snapshot!.policy.defaultAccess
        let title = label(name(launcher), size: 13, bold: true)
        let identity = vertical([])
        let iconSize: CGFloat = 24
        let iconToTitleSpacing: CGFloat = 8
        let identifier = launcher.flatMap(launcherBundleIdentifier)
        let image: NSImage
        if launcher == nil {
            image = LauncherIconView.defaultPolicyImage
        } else if let identifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
            image = NSWorkspace.shared.icon(forFile: url.path)
        } else {
            image = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        let icon = LauncherIconView(image: image)
        icon.widthAnchor.constraint(equalToConstant: iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: iconSize).isActive = true
        if !image.isTemplate {
            // Workspace icons include their shadow. Fade translucent pixels while preserving opaque artwork.
            let filter = CIFilter.colorPolynomial()
            filter.alphaCoefficients = CIVector(x: 0, y: 0.75, z: 0.25, w: 0)
            icon.wantsLayer = true
            icon.contentFilters = [filter]
        }
        if launcher == nil {
            icon.setAccessibilityElement(false)
        }
        let heading = NSStackView(views: [icon, title])
        heading.alignment = .centerY
        heading.spacing = 0
        heading.setCustomSpacing(iconToTitleSpacing, after: icon)
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        identity.addArrangedSubview(heading)
        heading.widthAnchor.constraint(lessThanOrEqualTo: identity.widthAnchor).isActive = true
        if let launcher {
            title.toolTip = launcher
            let settings = actionButton("Settings for \(name(launcher))", symbol: "gearshape") { [weak self] in self?.configure(launcher) }
            heading.addArrangedSubview(settings)
            let team = capture(#"subject\.OU\] = (?:"([^"]+)"|([^\s()]+))"#, in: launcher)
            let details = [identifier == title.stringValue ? nil : identifier, team].compactMap { $0 }
            if !details.isEmpty {
                let subtitle = label(details.joined(separator: " "), secondary: true)
                subtitle.lineBreakMode = .byWordWrapping
                if let team {
                    let text = NSMutableAttributedString(attributedString: subtitle.attributedStringValue)
                    let range = (text.string as NSString).range(of: team, options: [.backwards, .anchored])
                    text.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
                    subtitle.attributedStringValue = text
                }
                addFull(subtitle, to: identity)
            }
        }
        if drafts.contains(where: { $0.launcher == launcher }) {
            let edited = NSTextField(labelWithAttributedString: NSAttributedString(string: "EDITED", attributes: [
                .font: NSFont.systemFont(ofSize: 9, weight: .regular), .kern: 1,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            if let last = heading.arrangedSubviews.last { heading.setCustomSpacing(5, after: last) }
            heading.addArrangedSubview(edited)
        }
        let controls = vertical([])
        let regions = GatePolicyRegions(tool: tool, protection: access, denial: rule.denial)
        let track = GatePolicyTrack(tool: tool, access: access, denial: rule.denial) { [weak self] allow, boundary in
            guard let self, !self.busy else { return }
            let change: GatePolicyChange
            if self.tool == .gpg || self.tool == .ssh {
                change = allow ? .signing(access: regions.protection(at: boundary), deny: false) : .signing(access: access, deny: regions.denial(at: boundary) != nil)
            } else { change = allow ? .access(regions.protection(at: boundary)) : .denial(regions.denial(at: boundary)) }
            self.focusBoundary = (launcher, allow)
            self.stage(change, launcher: launcher)
        }
        addFull(track, to: controls)
        if let focusBoundary, focusBoundary.0 == launcher {
            track.restoreFocus(toAllow: focusBoundary.1)
        }
        if tool == .gh || tool == .aws {
            let regions = GatePolicyRegions(tool: tool, protection: access, denial: rule.denial)
            if regions.allowEnd > regions.denyStart { addFull(label("Denial overrides overlapping allow levels.", secondary: true), to: controls) }
        }
        return row(identity: identity, controls: controls)
    }
    private func stage(_ change: GatePolicyChange, launcher: String?) {
        guard !busy else { return }
        let draft = Draft(launcher: launcher, change: change)
        drafts.removeAll { $0.id == draft.id }
        if change.applying(to: baseRule(launcher)) != baseRule(launcher) { drafts.append(draft) }
        message = ""; render()
    }
    private func removeReference(_ launcher: String) {
        guard let snapshot, let window else { return }
        var edit = GateEdit(revision: snapshot.policy.revision, launcher: launcher, rule: baseRule(launcher))
        edit.remove = true; edit.launcherSettingsRevision = snapshot.launcherSettingsRevision
        let alert = NSAlert()
        alert.messageText = "Remove \(name(launcher)) from this gate?"
        alert.informativeText = "The gate’s remaining rules will apply. Removing the last reference also removes this launcher’s saved helper settings."
        alert.addButton(withTitle: "Remove"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertFirstButtonReturn { self?.submit(edit, draft: nil) }
        }
    }

    private func configure(_ launcher: String) {
        guard let snapshot, let window, window.attachedSheet == nil else { return }
        editor = GateEditor(policy: snapshot.policy, launcher: launcher, name: name(launcher), tool: tool,
            onRemove: { [weak self] in self?.removeReference(launcher) }) { [weak self] edit in
            guard let self else { return }; self.submit(edit, draft: nil)
        }
        window.beginSheet(editor!.window)
    }
    @objc private func openReview() {
        guard !busy, !drafts.isEmpty, let window, window.attachedSheet == nil else { return }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Review Changes"; panel.isReleasedWhenClosed = false
        reviewWindow = panel; renderReview(); window.beginSheet(panel)
    }
    private func closeReview() { if let panel = reviewWindow { panel.sheetParent?.endSheet(panel); panel.orderOut(nil) }; reviewWindow = nil }
    private func description(_ draft: Draft) -> String {
        let base = baseRule(draft.launcher)
        func title(_ value: SecretGateProtection) -> String { GatePolicyRegions.title(value, tool: tool) }
        func deny(_ value: SecretGateProtection?) -> String { value.map { $0 == .noAccess ? "All operations" : title($0) } ?? "None" }
        switch draft.change {
        case .access(let value): return "Allow ≤ \(title(base.access ?? snapshot!.policy.defaultAccess)) → \(title(value))"
        case .denial(let value): return "Deny ≥ \(deny(base.denial)) → \(deny(value))"
        case .signing(let value, let denied): return "\(base.denial == nil ? title(base.access ?? snapshot!.policy.defaultAccess) : "Deny") → \(denied ? "Deny" : title(value))"
        }
    }
    private func renderReview() {
        guard let panel = reviewWindow else { return }
        let stack = vertical([label("Review Changes", size: 20, bold: true), label("Apply each change separately. Unapplied changes remain pending. Each change is authenticated by the menu bar helper.", size: 13, secondary: true)], spacing: 16)
        let changes = vertical([], spacing: 16)
        for draft in drafts {
            let apply = button(busy ? "Waiting for Approval…" : "Apply") { [weak self] in self?.apply(draft) }
            addFull(vertical([label(name(draft.launcher), size: 13, bold: true), NSStackView(views: [label(description(draft), size: 13), NSView(), apply]), separator()]), to: changes)
        }
        if drafts.isEmpty { changes.addArrangedSubview(label("✓  Changes applied", size: 13)) }
        let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        changes.translatesAutoresizingMaskIntoConstraints = false
        let document = PolicyDocument(); document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(changes); scroll.documentView = document
        NSLayoutConstraint.activate([document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor), changes.leadingAnchor.constraint(equalTo: document.leadingAnchor), changes.trailingAnchor.constraint(equalTo: document.trailingAnchor), changes.topAnchor.constraint(equalTo: document.topAnchor), changes.bottomAnchor.constraint(equalTo: document.bottomAnchor)])
        addFull(scroll, to: stack); scroll.heightAnchor.constraint(equalToConstant: 230).isActive = true
        if !message.isEmpty { let error = label(message); error.textColor = .systemRed; addFull(error, to: stack) }
        let done = button("Done") { [weak self] in self?.closeReview(); self?.render() }; done.keyEquivalent = "\u{1b}"
        addFull(NSStackView(views: [NSView(), done]), to: stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView(); panel.contentView = content; content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24), stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24), stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 24), stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -24)])
    }
    private func apply(_ draft: Draft) {
        guard let snapshot, drafts.contains(where: { $0.id == draft.id && $0.change == draft.change }) else { return }
        submit(GateEdit(revision: snapshot.policy.revision, launcher: draft.launcher, rule: draft.change.applying(to: baseRule(draft.launcher))), draft: draft)
    }
    private func submit(_ edit: GateEdit, draft: Draft?) {
        guard !busy, let snapshot, let replacement = try? edit.applying(to: snapshot.policy) else { return }
        busy = true; expected = replacement; message = ""; render(); renderReview()
        save(edit) { [weak self] failure in
            guard let self else { return }
            if let failure { self.busy = false; self.expected = nil; self.message = failure }
            else { if let draft { self.drafts.removeAll { $0.id == draft.id } } }
            self.render(); self.renderReview()
        }
    }
}

@MainActor private final class LauncherIconView: NSImageView {
    static let defaultPolicyImage = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { bounds in
        // The visible app tile occupies 20 points within the 24-point icon canvas.
        let tile = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4.5, yRadius: 4.5)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 1.25
        shadow.shadowOffset = NSSize(width: 0, height: -0.75)
        shadow.set()
        NSColor.controlBackgroundColor.setFill()
        tile.fill()
        NSGraphicsContext.restoreGraphicsState()

        tile.addClip()
        NSColor.quaternaryLabelColor.setStroke()
        tile.lineWidth = 2
        tile.stroke()
        return true
    }


    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: 0, left: 1, bottom: 0, right: -1)
    }
}

@MainActor private final class PolicyDocument: NSView { override var isFlipped: Bool { true } }

public func launcherBundleIdentifier(_ requirement: String) -> String? {
    capture(#"identifier (?:"([^"]+)"|([^\s()]+))"#, in: requirement)
}
private func capture(_ pattern: String, in string: String) -> String? {
    guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) else { return nil }
    for index in 1..<match.numberOfRanges {
        if let range = Range(match.range(at: index), in: string) { return String(string[range]) }
    }
    return nil
}
