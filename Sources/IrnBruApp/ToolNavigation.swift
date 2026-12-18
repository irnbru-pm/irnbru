import AppKit
import IrnBruUI
import IrnBruAuthorization
import IrnBruInstallation

@MainActor final class ToolNavigation: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate, VerifiedLauncherNavigation {
    private let table = NSTableView()
    private let detail = NSViewController()
    private let pages: [(title: String, symbol: String, views: [NSView])]
    private let requiredPackages = Dictionary(uniqueKeysWithValues: CredentialTool.allCases.compactMap { tool in
        ManagedPackage(rawValue: tool.rawValue).map { (tool.title, $0.packageName) }
    })
    private let brandImages: [String: NSImage] = Dictionary(uniqueKeysWithValues: CredentialTool.allCases.compactMap { tool in
        guard let url = Bundle.module.url(forResource: tool.rawValue, withExtension: "svg", subdirectory: "SidebarMarks"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        return (tool.title, image)
    })
    private var installedPackages: Set<String> = []
    private var pendingSelection: Int?
    private var openGrantCounts: [Int: Int] = [:]
    private let packagesBadge = NSImageView()
    private let selectedPackagesCount = NSTextField(labelWithString: "")

    func setOutdatedCount(_ count: Int) {
        packagesBadge.image = CountBadge.image(count: count, kind: .outdated)
        selectedPackagesCount.stringValue = count.formatted()
        selectedPackagesCount.setAccessibilityLabel("outdated")
        updatePackagesCountVisibility()
    }

    private func updatePackagesCountVisibility() {
        let row = table.selectedRow
        let selected = pages.indices.contains(row) && pages[row].title == "Packages"
        let hasUpdates = packagesBadge.image != nil
        packagesBadge.isHidden = !hasUpdates || selected
        selectedPackagesCount.isHidden = !hasUpdates || !selected
        if let cell = packagesBadge.superview as? NSTableCellView {
            exposeSidebarContent(cell)
        }
    }

    private func exposeSidebarContent(_ cell: NSTableCellView) {
        // Explicit children bypass AppKit's filtering of hidden count views.
        cell.setAccessibilityChildren(cell.subviews.filter { $0 !== cell.imageView && !$0.isHidden })
    }

    var didSelectPage: ((String) -> Void)?
    var launcherToolbarItems: [NSToolbarItem] = []
    var scriptToolbarItems: [NSToolbarItem] = []
    var packageToolbarItems: [NSToolbarItem] = []
    var serviceToolbarItems: [NSToolbarItem] = []
    private lazy var credentialToolbarIdentifiers = Array(Set(pages.compactMap { $0.views.first as? CredentialToolPage }
        .flatMap { $0.toolbarItems.map(\.itemIdentifier) }))
    private var scrolls: [NSView] = []

    private lazy var identifiersItem: NSToolbarItem = {
        UserDefaults.standard.register(defaults: [launcherIdentifiersPreference: false])
        let title = "Show Bundle and Team IDs"
        let item = NSToolbarItem(itemIdentifier: .init("LauncherIdentifiers"))
        let button = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: title)!,
                              target: nil, action: nil)
        button.setButtonType(.pushOnPushOff)
        button.bezelStyle = .texturedRounded
        button.bind(.value, to: NSUserDefaultsController.shared, withKeyPath: "values." + launcherIdentifiersPreference)
        item.label = title
        item.toolTip = title
        item.view = button
        item.autovalidates = false
        return item
    }()

    private var selectedToolbarItems: [NSToolbarItem] {
        guard pages.indices.contains(table.selectedRow) else { return [] }
        let page = pages[table.selectedRow]
        if page.title == "Blessed Scripts" { return scriptToolbarItems }
        if page.title == "Services" { return serviceToolbarItems }
        if page.title == "Packages" { return packageToolbarItems }
        if page.title == "Verified Launchers" { return launcherToolbarItems }
        let credentialPage = page.views.first as? CredentialToolPage
        let showsIdentifiers = credentialPage != nil || ["SSH Agent", "GPG Signing"].contains(page.title)
        return draftItems + (showsIdentifiers ? [identifiersItem] : []) + (credentialPage?.toolbarItems ?? [])
    }

    private var pageToolbarIdentifiers: [NSToolbarItem.Identifier] {
        [identifiersItem.itemIdentifier] + GatePolicyTable.draftItemIDs
            + (packageToolbarItems + serviceToolbarItems + scriptToolbarItems).map(\.itemIdentifier)
            + credentialToolbarIdentifiers + launcherToolbarItems.map(\.itemIdentifier)
    }

    init(pages: [(title: String, symbol: String, views: [NSView])]) {
        self.pages = pages
        super.init(nibName: nil, bundle: nil)
        for (row, page) in pages.enumerated() {
            guard let tool = page.views.first as? CredentialToolPage else { continue }
            tool.execution.openGrantCountChanged = { [weak self] count in
                guard let self, openGrantCounts[row, default: 0] != count else { return }
                openGrantCounts[row] = count
                if isViewLoaded {
                    table.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integer: 0))
                }
            }
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func loadView() {
        super.loadView()
        let sidebar = NSViewController()
        let scroll = NSScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tool")))
        table.headerView = nil; table.style = .sourceList; table.rowSizeStyle = .default
        table.allowsEmptySelection = false; table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("Packages, Services, Blessed Scripts, hardened tools, integrations and settings")
        scroll.documentView = table; sidebar.view = scroll
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.minimumThickness = 204; item.maximumThickness = 300; item.canCollapse = true
        // Divider drags (490) take precedence over the sidebar width, then the page width.
        item.holdingPriority = NSLayoutConstraint.Priority(489)
        splitView.autosaveName = "MainSidebar"
        addSplitViewItem(item)
        detail.view = NSView()
        addSplitViewItem(NSSplitViewItem(viewController: detail))
        scrolls = pages.map { page in
            if ["Packages", "Services", "Blessed Scripts"].contains(page.title), let content = page.views.first { return content }
            let subtitle = NSTextField(wrappingLabelWithString: ["GitHub CLI": "Your GitHub credentials. Your approval.", "AWS CLI": "Protected credentials for your cloud tools.", "General": "Preferences for this Mac."][page.title] ?? "")
            subtitle.textColor = .secondaryLabelColor
            let hasOwnHeader = page.views.first is CredentialToolPage || ["Verified Launchers", "SSH Agent", "GPG Signing"].contains(page.title)
            let stack = NSStackView(views: (hasOwnHeader ? [] : [subtitle]) + page.views)
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 22
            stack.translatesAutoresizingMaskIntoConstraints = false
            let document = ToolDocument(); document.translatesAutoresizingMaskIntoConstraints = false
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
            scroll.documentView = document; document.addSubview(stack)
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),

                stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
                stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28),
            ])
            if !hasOwnHeader {
                stack.widthAnchor.constraint(lessThanOrEqualToConstant: 960).isActive = true
            }
            let preferredWidth = stack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
            preferredWidth.priority = NSLayoutConstraint.Priority(488); preferredWidth.isActive = true
            Self.fitContents(stack)
            return scroll
        }
        let storedSelection = UserDefaults.standard.string(forKey: "selectedNavigationPage")
        let selected = switch storedSelection {
        case "Irn Scripts": "Blessed Scripts"
        case "Credentials", "Secrets": "Keyring"
        default: storedSelection
        }
        updateToolRows()
        let row = pages.firstIndex { $0.title == selected && !$0.symbol.isEmpty } ?? 0
        let hidden = table.hiddenRowIndexes.contains(row) || !canSelect(row)
        table.selectRowIndexes(IndexSet(integer: hidden ? 0 : row), byExtendingSelection: false)
        showSelection()
        if hidden { pendingSelection = row }
    }
    func setInstalledPackages(_ names: Set<String>) {
        installedPackages = names
        if isViewLoaded { updateToolRows() }
    }

    private func updateToolRows() {
        let hidden = IndexSet(pages.indices.filter { row in
            guard let name = requiredPackages[pages[row].title] else { return false }
            return !installedPackages.contains(name)
        })
        let previous = table.hiddenRowIndexes
        if table.selectedRow >= 0, hidden.contains(table.selectedRow) { selectPackages() }
        if hidden != previous {
            table.hideRows(at: hidden.subtracting(previous), withAnimation: [])
            table.unhideRows(at: previous.subtracting(hidden), withAnimation: [])
        }
        if let row = pendingSelection, !hidden.contains(row), canSelect(row) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }
    static func fitContents(_ stack: NSStackView) {
        guard stack.orientation == .vertical else {
            for control in stack.arrangedSubviews {
                control.setContentCompressionResistancePriority(control is NSPopUpButton ? .defaultLow : .required, for: .horizontal)
                control.setContentHuggingPriority(.required, for: .horizontal)
            }
            return
        }
        for child in stack.arrangedSubviews {
            if let nested = child as? NSStackView {
                if nested.orientation == .horizontal {
                    nested.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
                    fitContents(nested)
                    continue
                }
                nested.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
                fitContents(nested)
            } else if let label = child as? NSTextField, label.maximumNumberOfLines != 1 {
                label.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
            }
        }
    }
    private var draftItems: [NSToolbarItem] {
        func visibleTable(in view: NSView) -> GatePolicyTable? {
            guard view.window != nil, !view.isHidden else { return nil }
            if let table = view as? GatePolicyTable { return table }
            for child in view.subviews {
                if let table = visibleTable(in: child) { return table }
            }
            return nil
        }
        return visibleTable(in: detail.view)?.draftToolbarItems ?? []
    }
    @objc private func draftToolbarChanged(_ notification: Notification) {
        guard isViewLoaded, let toolbar = view.window?.toolbar else { return }
        let desired = draftItems
        let current = toolbar.items.filter { GatePolicyTable.draftItemIDs.contains($0.itemIdentifier) }
        guard !current.elementsEqual(desired, by: { $0 === $1 }) else { return }
        for index in toolbar.items.indices.reversed() where GatePolicyTable.draftItemIDs.contains(toolbar.items[index].itemIdentifier) {
            toolbar.removeItem(at: index)
        }
        let start = toolbar.items.lastIndex { $0.itemIdentifier == .flexibleSpace }.map { $0 + 1 } ?? toolbar.items.count
        for (offset, item) in desired.enumerated() {
            toolbar.insertItem(withItemIdentifier: item.itemIdentifier, at: start + offset)
        }
    }
    func installToolbar(on window: NSWindow) {
        NotificationCenter.default.addObserver(self, selector: #selector(draftToolbarChanged(_:)),
            name: GatePolicyTable.draftToolbarChanged, object: nil)
        let toolbar = NSToolbar(identifier: "MainToolbar")
        toolbar.delegate = self; toolbar.displayMode = .iconOnly
        window.toolbar = toolbar; window.toolbarStyle = .unified
        toolbar.isVisible = true
        updateWindowTitle()
    }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        selectedToolbarItems.first { $0.itemIdentifier == identifier }
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        let leading: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator]
        let items = selectedToolbarItems.map(\.itemIdentifier)
        let titleItems = items.prefix(while: followsTitle)
        return leading + titleItems + [.flexibleSpace] + items.dropFirst(titleItems.count)
    }
    private func followsTitle(_ identifier: NSToolbarItem.Identifier) -> Bool {
        identifier.rawValue == "PackagesSummary"
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace] + pageToolbarIdentifiers
    }
    private func updateWindowTitle() {
        guard pages.indices.contains(table.selectedRow) else { return }
        let title = pages[table.selectedRow].title
        view.window?.title = title
        view.window?.titleVisibility = title == "Packages" ? .hidden : .visible
    }
    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { pages[row].symbol.isEmpty }
    private func canSelect(_ row: Int) -> Bool {
        !pages[row].symbol.isEmpty
    }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { canSelect(row) }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if pages[row].symbol.isEmpty {
            let label = NSTextField(labelWithString: pages[row].title)
            label.font = .systemFont(ofSize: 11, weight: .semibold)
            label.textColor = .secondaryLabelColor
            return label
        }
        // AppKit includes the symbol's default description in the row even
        // when its image view is ignored. Keep the separate badge descriptive.
        let icon = brandImages[pages[row].title] ?? NSImage(systemSymbolName: pages[row].symbol, accessibilityDescription: nil)
        if let count = openGrantCounts[row], count > 0 {
            let cell = OpenGrantCell()
            cell.textField?.stringValue = pages[row].title
            cell.imageView?.image = icon
            cell.badge.image = CountBadge.image(count: count, kind: .openGrants)
            exposeSidebarContent(cell)
            cell.toolTip = cell.badge.image?.accessibilityDescription
            return cell
        }
        let isPackages = pages[row].title == "Packages"
        let identifier = NSUserInterfaceItemIdentifier(isPackages ? "SidebarPackages" : "SidebarTool")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
        if cell.textField == nil {
            cell.identifier = identifier
            let label = NSTextField(labelWithString: "")
            let icon = NSImageView()
            icon.setAccessibilityElement(false)
            cell.addSubview(label); cell.addSubview(icon)
            cell.textField = label; cell.imageView = icon
        }
        if isPackages, packagesBadge.superview !== cell {
            packagesBadge.translatesAutoresizingMaskIntoConstraints = false
            selectedPackagesCount.translatesAutoresizingMaskIntoConstraints = false
            selectedPackagesCount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            selectedPackagesCount.textColor = .secondaryLabelColor
            cell.addSubview(packagesBadge)
            cell.addSubview(selectedPackagesCount)
            updatePackagesCountVisibility()
            NSLayoutConstraint.activate([
                packagesBadge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                packagesBadge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                selectedPackagesCount.centerXAnchor.constraint(equalTo: packagesBadge.centerXAnchor),
                selectedPackagesCount.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.textColor = canSelect(row) ? .labelColor : .disabledControlTextColor
        cell.imageView?.alphaValue = canSelect(row) ? 1 : 0.4
        cell.textField?.stringValue = pages[row].title
        cell.imageView?.image = icon
        exposeSidebarContent(cell)
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showSelection() }
    var revealLauncher: ((String) -> Void)?

    func showVerifiedLauncher(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue,
              let row = pages.firstIndex(where: { $0.title == "Verified Launchers" }) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        revealLauncher?(id)
    }

    func selectTool(_ tool: String, requestID: UUID? = nil) {
        guard let title = tool == "scripts" ? "Blessed Scripts" : CredentialTool(rawValue: tool)?.title,
              let row = pages.firstIndex(where: { $0.title == title }), scrolls.indices.contains(row) else { return }
        let document = (scrolls[row] as? NSScrollView)?.documentView as? ToolDocument
        document?.requestedApproval = requestID
        if table.hiddenRowIndexes.contains(row) {
            pendingSelection = row
        } else {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
    }

    static func anchor(for id: UUID, in view: NSView) -> ApprovalRowAnchor? {
        if let anchor = view as? ApprovalRowAnchor, anchor.requestID == id { return anchor }
        for child in view.subviews {
            if let match = anchor(for: id, in: child) { return match }
        }
        return nil
    }

    func selectPackages() { table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false) }
    func selectGeneral() { table.selectRowIndexes(IndexSet(integer: pages.count - 1), byExtendingSelection: false) }
    private func showSelection() {
        pendingSelection = nil
        updatePackagesCountVisibility()
        let row = table.selectedRow
        guard scrolls.indices.contains(row) else { return }
        for child in detail.view.subviews { child.removeFromSuperview() }
        let scroll = scrolls[row]; scroll.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: detail.view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: detail.view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: detail.view.topAnchor), scroll.bottomAnchor.constraint(equalTo: detail.view.bottomAnchor),
        ])
        updateWindowTitle()
        if let toolbar = view.window?.toolbar {
            let managed = pageToolbarIdentifiers
            for index in toolbar.items.indices.reversed() where managed.contains(toolbar.items[index].itemIdentifier) {
                toolbar.removeItem(at: index)
            }
            for identifier in selectedToolbarItems.map(\.itemIdentifier) {
                let index = followsTitle(identifier)
                    ? (toolbar.items.firstIndex { $0.itemIdentifier == .sidebarTrackingSeparator }.map { $0 + 1 } ?? 0)
                    : toolbar.items.count
                toolbar.insertItem(withItemIdentifier: identifier, at: index)
            }
        }
        didSelectPage?(pages[row].title)
        UserDefaults.standard.set(pages[row].title, forKey: "selectedNavigationPage")
        view.window?.recalculateKeyViewLoop()
    }
}


@MainActor enum ToolLayout {
    @discardableResult
    static func addGroup(_ title: String, _ controls: [NSView], to stack: NSStackView, accessory: NSView? = nil) -> NSTextField {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
        heading.setAccessibilityLabel(title)
        stack.addArrangedSubview(heading)
        stack.setCustomSpacing(8, after: heading)
        let group = card(controls, accessory: accessory, alignment: .top, fillColor: .quaternarySystemFill)
        if accessory == nil {
            for control in controls where !(control is NSStackView) {
                control.widthAnchor.constraint(equalTo: group.widthAnchor,
                    constant: -(group.edgeInsets.left + group.edgeInsets.right)).isActive = true
            }
        }
        stack.addArrangedSubview(group)
        group.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return heading
    }
    static func section(_ title: String, _ views: [NSView], accessory: NSView? = nil, alignment: NSLayoutConstraint.Attribute = .centerY, bordered: Bool = false) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        return card([heading] + views, accessory: accessory, alignment: alignment, bordered: bordered || accessory != nil)
    }
    static func card(_ views: [NSView], accessory: NSView? = nil, alignment: NSLayoutConstraint.Attribute = .centerY, bordered: Bool = false, fillColor: NSColor = .controlBackgroundColor) -> NSStackView {
        var content = views
        if let accessory {
            let text = NSStackView(views: views)
            text.orientation = .vertical; text.alignment = .leading; text.spacing = 12
            ToolNavigation.fitContents(text)
            for scroll in views.compactMap({ $0 as? NSScrollView }) {
                scroll.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
            }
            let row = NSStackView(views: [text, accessory])
            row.alignment = alignment; row.distribution = .fill; row.spacing = 20
            content = [row]
        }
        let stack = ToolSection(views: content)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        stack.wantsLayer = true; stack.layer?.cornerRadius = 10
        stack.fillColor = fillColor
        if bordered {
            stack.layer?.borderWidth = 1
            stack.layer?.borderColor = NSColor.gray.withAlphaComponent(0.25).cgColor
        }
        ToolNavigation.fitContents(stack)
        if accessory != nil, let row = content.first {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor,
                constant: -(stack.edgeInsets.left + stack.edgeInsets.right)).isActive = true
        }
        return stack
    }
    static func disclosure(_ title: String, _ views: [NSView]) -> NSView {
        let content = NSStackView(views: views)
        content.orientation = .vertical; content.alignment = .leading; content.spacing = 10
        ToolNavigation.fitContents(content)
        return ToolDisclosure(title: title, content: content)
    }
}

@MainActor private final class ToolDisclosure: NSStackView {
    private let content: NSView
    init(title: String, content: NSView) {
        self.content = content
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 10
        let button = NSButton(title: "", target: self, action: #selector(toggle(_:)))
        button.setAccessibilityLabel(title)
        button.bezelStyle = .disclosure; button.setButtonType(.onOff)
        let label = NSTextField(labelWithString: title)
        addArrangedSubview(NSStackView(views: [button, label])); addArrangedSubview(content)
        content.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        content.isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    @objc private func toggle(_ sender: NSButton) { content.isHidden = sender.state != .on }
}

@MainActor private final class ToolDocument: NSView {
    override var isFlipped: Bool { true }

    // The sidebar, SSH key and history can all finish loading after navigation.
    var requestedApproval: UUID? {
        didSet { if requestedApproval != nil { needsLayout = true } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { requestedApproval = nil }
    }

    override func layout() {
        super.layout()
        guard requestedApproval != nil else { return }
        // SwiftUI lays out the row after its enclosing document.
        DispatchQueue.main.async { [weak self] in self?.revealApproval() }
    }

    private func revealApproval() {
        guard let id = requestedApproval, window != nil, let scroll = enclosingScrollView,
              let anchor = ToolNavigation.anchor(for: id, in: self), !anchor.isHiddenOrHasHiddenAncestor,
              anchor.bounds.height > 0, scroll.contentSize.height > 0 else { return }
        requestedApproval = nil
        var rect = convert(anchor.bounds, from: anchor).insetBy(dx: 0, dy: -16)
        rect.size.height = min(rect.height, scroll.contentSize.height)
        scrollToVisible(rect)
    }
}
@MainActor private final class ToolSection: NSStackView {
    var fillColor = NSColor.controlBackgroundColor {
        didSet { updateBackground() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
    }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
        }
    }
}

@MainActor private final class OpenGrantCell: NSTableCellView {
    let badge = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        let icon = NSImageView()
        let title = NSTextField(labelWithString: "")
        title.lineBreakMode = .byTruncatingTail
        icon.setAccessibilityElement(false)
        addSubview(icon)
        addSubview(title)
        addSubview(badge)
        imageView = icon
        textField = title
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func layout() {
        super.layout()
        let size = badge.intrinsicContentSize
        badge.frame = NSRect(x: bounds.maxX - size.width - 4, y: (bounds.height - size.height) / 2,
                             width: size.width, height: size.height)
        if let title = textField {
            title.frame.size.width = max(0, badge.frame.minX - title.frame.minX - 4)
        }
    }
}
