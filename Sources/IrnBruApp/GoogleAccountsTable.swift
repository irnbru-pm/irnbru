import AppKit

@MainActor final class GoogleAccountsTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    var selectionChanged: ((String?) -> Void)?
    private var accounts: [String] = []
    private var selection: String? {
        accounts.indices.contains(table.selectedRow) ? accounts[table.selectedRow] : nil
    }

    init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: .init("account"))
        column.title = "Account"
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Google Cloud accounts")
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        documentView = table
        hasVerticalScroller = true
        borderType = .bezelBorder
        heightAnchor.constraint(equalToConstant: 100).isActive = true
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func update(_ names: [String]) {
        guard accounts != names else { return }
        let previous = selection
        accounts = names
        table.reloadData()
        if !names.isEmpty {
            let index = previous.flatMap { names.firstIndex(of: $0) } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        isHidden = names.isEmpty
        selectionChanged?(selection)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { accounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn else { return nil }
        if let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView {
            cell.textField?.stringValue = accounts[row]
            return cell
        }
        let cell = NSTableCellView()
        cell.identifier = column.identifier
        let label = NSTextField(labelWithString: accounts[row])
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged?(selection) }
}
