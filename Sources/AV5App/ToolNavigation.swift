import AppKit

@MainActor final class ToolNavigation: NSSplitViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView()
    private let detail = NSViewController()
    private let pages: [(title: String, symbol: String, views: [NSView])]
    private var scrolls: [NSScrollView] = []

    init(pages: [(title: String, symbol: String, views: [NSView])]) {
        self.pages = pages
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }
    override func loadView() {
        super.loadView()
        let sidebar = NSViewController()
        let scroll = NSScrollView()
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tool")))
        table.headerView = nil; table.style = .sourceList; table.rowHeight = 38
        table.allowsEmptySelection = false; table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("Tools and settings")
        scroll.documentView = table; sidebar.view = scroll
        let item = NSSplitViewItem(sidebarWithViewController: sidebar)
        item.minimumThickness = 185; item.maximumThickness = 220; item.canCollapse = false
        addSplitViewItem(item)
        detail.view = NSView()
        addSplitViewItem(NSSplitViewItem(viewController: detail))
        scrolls = pages.map { page in
            let heading = NSTextField(labelWithString: page.title)
            heading.font = .systemFont(ofSize: 26, weight: .bold)
            let subtitle = NSTextField(wrappingLabelWithString: ["GitHub CLI": "Your GitHub credentials. Your approval.", "AWS CLI": "Protected credentials for your cloud tools.", "SSH Agent": "Authenticate with keys held by Automic Vault.", "GPG Signing": "Sign commits without exposing your private key.", "Blessed Scripts": "Reviewed scripts with explicit credential permissions.", "General": "Preferences for this Mac."][page.title] ?? "")
            subtitle.textColor = .secondaryLabelColor
            let stack = NSStackView(views: [heading, subtitle] + page.views)
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 22
            stack.setCustomSpacing(8, after: heading)
            stack.translatesAutoresizingMaskIntoConstraints = false
            let document = ToolDocument(); document.translatesAutoresizingMaskIntoConstraints = false
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
            scroll.documentView = document; document.addSubview(stack)
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
                stack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -28),
                stack.widthAnchor.constraint(lessThanOrEqualToConstant: 960),
                stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 28),
                stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28),
            ])
            let preferredWidth = stack.widthAnchor.constraint(equalTo: document.widthAnchor, constant: -56)
            preferredWidth.priority = .defaultHigh; preferredWidth.isActive = true
            Self.fitContents(stack)
            return scroll
        }
        let selected = UserDefaults.standard.integer(forKey: "selectedToolPage")
        table.selectRowIndexes(IndexSet(integer: pages.indices.contains(selected) ? selected : 0), byExtendingSelection: false)
        showSelection()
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
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { row == pages.count - 1 ? 58 : 38 }
    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: pages[row].title)
        let icon = NSImageView(image: NSImage(systemSymbolName: pages[row].symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        icon.setAccessibilityElement(false)
        cell.textField = label; cell.imageView = icon
        for child in [icon, label] { child.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(child) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        if row == pages.count - 1 {
            let separator = NSBox(); separator.boxType = .separator; separator.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(separator)
            NSLayoutConstraint.activate([separator.topAnchor.constraint(equalTo: cell.topAnchor), separator.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), separator.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8)])
        }
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { showSelection() }
    func selectTool(_ tool: String) {
        guard let row = ["gh", "aws", "ssh", "gpg"].firstIndex(of: tool) else { return }
        table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    func selectGeneral() { table.selectRowIndexes(IndexSet(integer: pages.count - 1), byExtendingSelection: false) }
    private func showSelection() {
        let row = table.selectedRow
        guard scrolls.indices.contains(row) else { return }
        for child in detail.view.subviews { child.removeFromSuperview() }
        let scroll = scrolls[row]; scroll.translatesAutoresizingMaskIntoConstraints = false
        detail.view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: detail.view.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: detail.view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: detail.view.topAnchor), scroll.bottomAnchor.constraint(equalTo: detail.view.bottomAnchor),
        ])
        UserDefaults.standard.set(row, forKey: "selectedToolPage")
        view.window?.recalculateKeyViewLoop()
    }
}


@MainActor enum ToolLayout {
    static func section(_ title: String, _ views: [NSView]) -> NSStackView {
        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        let stack = ToolSection(views: [heading] + views)
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        stack.wantsLayer = true; stack.layer?.cornerRadius = 10
        stack.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        ToolNavigation.fitContents(stack)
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
}
@MainActor private final class ToolSection: NSStackView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
    }
}
