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
        item.minimumThickness = 185; item.maximumThickness = 260; item.canCollapse = false
        addSplitViewItem(item)
        detail.view = NSView()
        addSplitViewItem(NSSplitViewItem(viewController: detail))
        scrolls = pages.map { page in
            let heading = NSTextField(labelWithString: page.title)
            heading.font = .systemFont(ofSize: 26, weight: .bold)
            let stack = NSStackView(views: [heading] + page.views)
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 22
            stack.translatesAutoresizingMaskIntoConstraints = false
            let document = NSView(); document.translatesAutoresizingMaskIntoConstraints = false
            let scroll = NSScrollView(); scroll.hasVerticalScroller = true; scroll.drawsBackground = false
            scroll.documentView = document; document.addSubview(stack)
            NSLayoutConstraint.activate([
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
                stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
                stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 28),
                stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28),
            ])
            fitContents(stack)
            return scroll
        }
        let selected = UserDefaults.standard.integer(forKey: "selectedToolPage")
        table.selectRowIndexes(IndexSet(integer: pages.indices.contains(selected) ? selected : 0), byExtendingSelection: false)
        showSelection()
    }
    private func fitContents(_ stack: NSStackView) {
        guard stack.orientation == .vertical else { return }
        for child in stack.arrangedSubviews {
            if let nested = child as? NSStackView, nested.orientation == .vertical {
                nested.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                fitContents(nested)
            } else if let label = child as? NSTextField, label.maximumNumberOfLines != 1 {
                label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { pages.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: pages[row].title)
        let icon = NSImageView(image: NSImage(systemSymbolName: pages[row].symbol, accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .secondaryLabelColor
        cell.textField = label; cell.imageView = icon
        for child in [icon, label] { child.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(child) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8), icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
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
