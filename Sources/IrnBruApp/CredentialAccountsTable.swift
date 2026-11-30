import AppKit

@MainActor final class CredentialAccountsTable: NSScrollView, NSTableViewDataSource, NSTableViewDelegate {
    struct Row: Equatable {
        let id: String
        let title: String
        var details: [String] = []
    }

    let table = NSTableView()
    var selectionChanged: ((String?) -> Void)?
    private var accounts: [Row] = []
    private var selection: Row? {
        accounts.indices.contains(table.selectedRow) ? accounts[table.selectedRow] : nil
    }

    init(label: String, columns: [String]) {
        super.init(frame: .zero)
        for title in columns {
            let column = NSTableColumn(identifier: .init(title))
            column.title = title
            column.width = 140
            column.resizingMask = .autoresizingMask
            table.addTableColumn(column)
        }
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel(label)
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

    func update(_ names: [Row]) {
        guard accounts != names else { return }
        let previous = selection?.id
        accounts = names
        table.reloadData()
        if !names.isEmpty {
            let index = names.firstIndex { $0.id == previous } ?? 0
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        isHidden = names.isEmpty
        selectionChanged?(selection?.title)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { accounts.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, let index = tableView.tableColumns.firstIndex(of: column) else { return nil }
        let text = index == 0 ? accounts[row].title : accounts[row].details[index - 1]
        if let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView {
            cell.textField?.stringValue = text
            return cell
        }
        let cell = NSTableCellView()
        cell.identifier = column.identifier
        let label = NSTextField(labelWithString: text)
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

    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged?(selection?.title) }
}
