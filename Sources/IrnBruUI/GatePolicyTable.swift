import AppKit
import CoreImage.CIFilterBuiltins
import IrnBruAuthorization

@MainActor @objc public protocol VerifiedLauncherNavigation {
    func showVerifiedLauncher(_ sender: NSButton)
}

@MainActor public final class GatePolicyTable: NSStackView {
    private struct Draft {
        let launcher: String?
        let change: GatePolicyChange
        var id: String { (launcher ?? "") + (isDenial ? ":deny" : ":allow") }
        var isDenial: Bool { if case .denial = change { true } else { false } }
    }
    private let tool: GatePolicyTool
    private let save: ([GateEdit], @escaping @MainActor (String?) -> Void) -> Void
    private var snapshot: ApprovalSnapshot?
    private var drafts: [Draft] = []
    private var pausedDrafts: [String: (policy: GateConfiguration, edits: [Draft])] = [:]
    private var expected: GateConfiguration?
    private var rowActions: [NSStackView] = []
    private weak var hoveredActions: NSStackView?
    private var hoverArea: NSTrackingArea?
    private var busy = false
    private var focusBoundary: (String?, Bool)?

    public init(tool: GatePolicyTool, save: @escaping ([GateEdit], @escaping @MainActor (String?) -> Void) -> Void) {
        self.tool = tool; self.save = save; super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 14
        render()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    public func clearSelection() {
        if let snapshot, let id = snapshot.selectedGate, !busy, !drafts.isEmpty {
            pausedDrafts[id] = (snapshot.policy, drafts)
        }
        snapshot = nil
        drafts.removeAll()
        expected = nil
        busy = false
        render()
        notifyToolbar()
    }

    public func update(_ value: ApprovalSnapshot) {
        guard snapshot?.policy != value.policy || snapshot?.launcherNames != value.launcherNames || snapshot?.listedLaunchers != value.listedLaunchers || snapshot?.launcherSettingsRevision != value.launcherSettingsRevision else { return }
        if let old = snapshot, old.policy.revision != value.policy.revision {
            if let expected, expected.defaultAccess == value.policy.defaultAccess,
               expected.defaultDenial == value.policy.defaultDenial, expected.launchers == value.policy.launchers,
               expected.requireTouchID == value.policy.requireTouchID {
                drafts.removeAll(); self.expected = nil; busy = false
            } else {
                if busy || !drafts.isEmpty { showFailure("The gate changed. Review its current policy before making further changes.") }
                drafts.removeAll(); expected = nil; busy = false
            }
        }
        if snapshot == nil, let id = value.selectedGate, let paused = pausedDrafts.removeValue(forKey: id) {
            if paused.policy == value.policy {
                drafts = paused.edits
            } else {
                showFailure("This credential’s rules changed. Review them before editing again.")
            }
        }
        snapshot = value; render()
    }
    private func baseRule(_ launcher: String?) -> LauncherRule {
        guard let policy = snapshot?.policy else { return LauncherRule(access: .noAccess, runtime: .hardened) }
        return launcher.flatMap { policy.launchers[$0] } ?? policy.defaultRule
    }
    private func effectiveRule(_ launcher: String?) -> LauncherRule {
        drafts.filter { $0.launcher == launcher }.reduce(baseRule(launcher)) { $1.change.applying(to: $0) }
    }
    private func name(_ launcher: String?) -> String {
        guard let launcher else { return "Default Policy" }
        return launcherDisplayName(launcher, saved: snapshot?.launcherNames[launcher])
    }
    private func clear(_ stack: NSStackView) {
        for child in stack.arrangedSubviews { stack.removeArrangedSubview(child); child.removeFromSuperview() }
    }
    private func separator() -> NSView { let box = NSBox(); box.boxType = .separator; return box }
    public static let draftItemIDs = ["RevertPolicyChanges", "SavePolicyChanges"].map(NSToolbarItem.Identifier.init(rawValue:))
    private lazy var draftItems = zip(Self.draftItemIDs, ["Revert", "Save"]).map { id, title in
        let item = NSToolbarItem(itemIdentifier: id)
        item.title = title; item.label = title; item.isBordered = true
        item.target = self; item.action = id == Self.draftItemIDs.first ? #selector(revertDrafts) : #selector(saveDrafts)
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
    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let notifications = NotificationCenter.default
        notifications.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        if window != nil, let clip = enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            notifications.addObserver(self, selector: #selector(refreshHover), name: NSView.boundsDidChangeNotification, object: clip)
        }
        refreshHover()
        notifyToolbar()
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if hoverArea == nil {
            let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            hoverArea = area
        }
        refreshHover()
    }

    @objc private func refreshHover() {
        let actions = window.flatMap { window -> NSStackView? in
            guard window.isKeyWindow, !isHiddenOrHasHiddenAncestor else { return nil }
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            guard visibleRect.contains(point) else { return nil }
            return rowActions.first { actions in
                guard let row = actions.superview else { return false }
                return row.bounds.contains(row.convert(point, from: self))
            }
        }
        guard actions !== hoveredActions else { return }
        hoveredActions?.isHidden = true
        actions?.isHidden = false
        hoveredActions = actions
    }

    public override func mouseEntered(with event: NSEvent) { refreshHover() }
    public override func mouseMoved(with event: NSEvent) { refreshHover() }
    public override func mouseExited(with event: NSEvent) { refreshHover() }

    @objc private func revertDrafts() {
        guard !busy else { return }
        drafts.removeAll()
        render()
    }
    private func render() {
        clear(self)
        rowActions.removeAll()
        let table = vertical([], spacing: 0)
        let titles = GatePolicyRegions.levels(for: tool).map { GatePolicyRegions.title($0, tool: tool) } + ((tool != .ssh) ? ["Unknown"] : [])
        let columns = NSStackView(views: titles.map { label($0, secondary: true) }); columns.distribution = .fillEqually; columns.spacing = 0
        for case let item as NSTextField in columns.arrangedSubviews { item.alignment = .center }
        addFull(row(identity: label("Verified Launcher", secondary: true), controls: columns), to: table)
        addFull(table, to: self)
        guard let snapshot else { return }
        let launchers = snapshot.policyLauncherIDs.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
        for launcher in launchers.map(Optional.some) + [nil] {
            addFull(separator(), to: table)
            addFull(policyRow(launcher), to: table)
        }
        for item in draftToolbarItems { item.isEnabled = !busy }
        refreshHover()
        notifyToolbar()
        window?.recalculateKeyViewLoop()
        focusBoundary = nil
    }
    private func row(identity: NSView, controls: NSView) -> NSStackView {
        identity.widthAnchor.constraint(equalToConstant: 190).isActive = true
        let row = NSStackView(views: [identity, controls])
        row.spacing = 16; row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 14, left: 0, bottom: 14, right: 0)
        controls.widthAnchor.constraint(equalTo: row.widthAnchor, constant: -206).isActive = true
        return row
    }
    private func rowButton(_ title: String, symbol: String, launcher: String, action: Selector) -> NSButton {
        let control = NSButton(title: title, target: self, action: action)
        control.identifier = .init(launcher)
        control.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        control.imagePosition = .imageOnly
        control.controlSize = .small
        control.bezelStyle = .glass
        control.toolTip = title
        control.setAccessibilityLabel(title)
        control.widthAnchor.constraint(equalToConstant: 28).isActive = true
        control.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return control
    }
    private func policyRow(_ launcher: String?) -> NSView {
        let rule = effectiveRule(launcher)
        let access = rule.access ?? .noAccess
        let (identity, heading) = launcherIdentityColumn(launcher, displayName: name(launcher))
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
            let change: GatePolicyChange = allow ? .access(regions.protection(at: boundary)) : .denial(regions.denial(at: boundary))
            self.focusBoundary = (launcher, allow)
            self.stage(change, launcher: launcher)
        }
        addFull(track, to: controls)
        if let focusBoundary, focusBoundary.0 == launcher {
            track.restoreFocus(toAllow: focusBoundary.1)
        }
        if regions.allowEnd > regions.denyStart {
            addFull(label("Denial overrides overlapping allow levels.", secondary: true), to: controls)
        }
        let line = row(identity: identity, controls: controls)
        if let launcher {
            let show = rowButton("Show \(name(launcher)) in Verified Launchers", symbol: "arrow.right.circle",
                                 launcher: launcher, action: #selector(revealLauncher(_:)))
            let remove = rowButton("Remove rule for \(name(launcher))", symbol: "trash", launcher: launcher,
                                   action: #selector(removeReference(_:)))
            remove.isEnabled = !busy && drafts.isEmpty
            let actions = NSStackView(views: [show, remove])
            actions.spacing = 4
            actions.isHidden = true
            actions.translatesAutoresizingMaskIntoConstraints = false
            line.addSubview(actions, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                actions.centerYAnchor.constraint(equalTo: track.centerYAnchor),
                actions.trailingAnchor.constraint(equalTo: track.leadingAnchor, constant: -4),
            ])
            rowActions.append(actions)
        }
        return line
    }
    private func stage(_ change: GatePolicyChange, launcher: String?) {
        guard !busy else { return }
        let draft = Draft(launcher: launcher, change: change)
        drafts.removeAll { $0.id == draft.id }
        if change.applying(to: baseRule(launcher)) != baseRule(launcher) { drafts.append(draft) }
        render()
    }
    @objc private func revealLauncher(_ sender: NSButton) {
        nextResponder?.tryToPerform(#selector(VerifiedLauncherNavigation.showVerifiedLauncher(_:)), with: sender)
    }

    @objc private func removeReference(_ sender: NSButton) {
        guard !busy, drafts.isEmpty, let launcher = sender.identifier?.rawValue,
              let snapshot, let window, window.attachedSheet == nil else { return }
        var edit = GateEdit(revision: snapshot.policy.revision, launcher: launcher, rule: baseRule(launcher))
        edit.remove = true; edit.launcherSettingsRevision = snapshot.launcherSettingsRevision
        let alert = NSAlert()
        alert.messageText = "Remove \(name(launcher)) from this gate?"
        alert.informativeText = "The gate’s remaining rules will apply. Removing the last reference also removes this launcher’s saved helper settings."
        let added = GatePolicyRegions.addedAuthority(tool: tool, from: edit.rule, to: snapshot.policy.defaultRule)
        if !added.isEmpty { alert.informativeText += "\n\n" + added.joined(separator: "\n") }
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove Rule").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.submit([edit]) }
        }
    }

    @objc private func saveDrafts() {
        guard let snapshot, !drafts.isEmpty else { return }
        let edits = Set(drafts.map(\.launcher)).map { launcher in
            GateEdit(revision: snapshot.policy.revision, launcher: launcher, rule: effectiveRule(launcher))
        }
        let changes = edits.compactMap { edit -> String? in
            let added = GatePolicyRegions.addedAuthority(tool: tool, from: baseRule(edit.launcher), to: edit.rule)
            return added.isEmpty ? nil : ([name(edit.launcher)] + added).joined(separator: "\n")
        }
        GatePolicyRegions.confirmExpansion(changes.sorted(), tool: tool, in: window) { [weak self] in
            guard self?.snapshot?.selectedGate == snapshot.selectedGate,
                  self?.snapshot?.policy.revision == snapshot.policy.revision else { return }
            self?.submit(edits)
        }
    }
    private func showFailure(_ message: String) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: window)
    }

    private func submit(_ edits: [GateEdit]) {
        guard !busy, let snapshot else { return }
        do {
            let replacement = try edits.applying(to: snapshot.policy)
            busy = true; expected = replacement; render()
            save(edits) { [weak self] failure in
                guard let self, self.expected?.revision == replacement.revision else { return }
                if let failure { self.busy = false; self.expected = nil; self.showFailure(failure) }
                else { self.drafts.removeAll() }
                self.render()
            }
        } catch {
            showFailure(error.localizedDescription)
            render()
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

@MainActor public func launcherDisplayName(_ launcher: String, saved: String?) -> String {
    let identifier = launcherBundleIdentifier(launcher)
    if let saved, !saved.isEmpty, saved != launcher, saved != identifier { return saved }
    if let identifier, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
        return url.deletingPathExtension().lastPathComponent
    }
    return identifier ?? "Verified Launcher"
}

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

@MainActor private func label(_ text: String, size: CGFloat = 11, bold: Bool = false, secondary: Bool = false) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: size, weight: bold ? .semibold : .regular)
    label.textColor = secondary ? .secondaryLabelColor : .labelColor
    return label
}
@MainActor private func vertical(_ views: [NSView], spacing: CGFloat = 6) -> NSStackView {
    let stack = NSStackView(views: views); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = spacing
    return stack
}
@MainActor private func addFull(_ view: NSView, to stack: NSStackView) {
    stack.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
}

public let launcherIdentifiersPreference = "showLauncherIdentifiers"

@MainActor public func launcherIdentityColumn(_ launcher: String?, displayName: String, accessory: NSView? = nil) -> (NSView, NSStackView) {
    let title = label(displayName, size: 13, bold: true)
    let identity = NSView()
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
    heading.translatesAutoresizingMaskIntoConstraints = false
    identity.addSubview(heading)
    heading.leadingAnchor.constraint(equalTo: identity.leadingAnchor).isActive = true
    heading.trailingAnchor.constraint(lessThanOrEqualTo: identity.trailingAnchor).isActive = true
    let centered = heading.centerYAnchor.constraint(equalTo: identity.centerYAnchor)
    if let launcher {
        title.toolTip = launcher
        if let accessory { heading.addArrangedSubview(accessory) }
        let team = capture(#"subject\.OU\] = (?:"([^"]+)"|([^\s()]+))"#, in: launcher)
        let details = [identifier == title.stringValue ? nil : identifier, team].compactMap { $0 }
        if !details.isEmpty {
            let subtitle = LauncherIdentifiersLabel(wrappingLabelWithString: details.joined(separator: " "))
            subtitle.font = .systemFont(ofSize: 11)
            subtitle.textColor = .secondaryLabelColor
            subtitle.lineBreakMode = .byWordWrapping
            if let team {
                let text = NSMutableAttributedString(attributedString: subtitle.attributedStringValue)
                let range = (text.string as NSString).range(of: team, options: [.backwards, .anchored])
                text.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: range)
                subtitle.attributedStringValue = text
            }
            // Keep the detailed height even while the heading is centered over the hidden IDs.
            let headingSpace = NSLayoutGuide()
            identity.addLayoutGuide(headingSpace)
            subtitle.translatesAutoresizingMaskIntoConstraints = false
            identity.addSubview(subtitle)
            NSLayoutConstraint.activate([
                headingSpace.topAnchor.constraint(equalTo: identity.topAnchor),
                headingSpace.heightAnchor.constraint(equalTo: heading.heightAnchor),
                subtitle.topAnchor.constraint(equalTo: headingSpace.bottomAnchor, constant: 6),
                subtitle.leadingAnchor.constraint(equalTo: identity.leadingAnchor),
                subtitle.trailingAnchor.constraint(equalTo: identity.trailingAnchor),
                subtitle.bottomAnchor.constraint(equalTo: identity.bottomAnchor),
            ])
            subtitle.headingCentered = centered
            subtitle.headingAtTop = heading.topAnchor.constraint(equalTo: identity.topAnchor)
            subtitle.headingAtTop?.isActive = true
            subtitle.bind(.hidden, to: NSUserDefaultsController.shared, withKeyPath: "values." + launcherIdentifiersPreference,
                          options: [.valueTransformerName: NSValueTransformerName.negateBooleanTransformerName,
                                    .nullPlaceholder: true])
            return (identity, heading)
        }
    }
    centered.isActive = true
    identity.heightAnchor.constraint(equalTo: heading.heightAnchor).isActive = true
    return (identity, heading)
}

@MainActor private final class LauncherIdentifiersLabel: NSTextField {
    var headingAtTop: NSLayoutConstraint?
    var headingCentered: NSLayoutConstraint?
    override var isHidden: Bool {
        didSet {
            if isHidden {
                headingAtTop?.isActive = false
                headingCentered?.isActive = true
            } else {
                headingCentered?.isActive = false
                headingAtTop?.isActive = true
            }
        }
    }
}
