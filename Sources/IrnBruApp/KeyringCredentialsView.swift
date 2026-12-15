import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class KeyringCredentialsView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    let addItem = NSToolbarItem(itemIdentifier: .init("AddSecret"))
    let refreshItem = NSToolbarItem(itemIdentifier: .init("RefreshCredentials"))
    private let scroll = CredentialTableScrollView()
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Loading secrets…")
    private let peer: () -> EngineService?
    var selectionChanged: ((String?) -> Void)?
    func tableViewSelectionDidChange(_ notification: Notification) { publishSelection() }
    private func publishSelection() {
        selectionChanged?(records.indices.contains(table.selectedRow) ? records[table.selectedRow].name : nil)
    }

    private var records: [SecretSummary] = []
    private var request = UUID()
    private var loading = false

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        addItem.label = "Add Secret"; addItem.toolTip = addItem.label
        addItem.image = NSImage(systemSymbolName: "plus", accessibilityDescription: addItem.label)
        addItem.target = self; addItem.action = #selector(add)
        refreshItem.label = "Refresh Secrets"; refreshItem.toolTip = refreshItem.label
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: refreshItem.label)
        refreshItem.target = self; refreshItem.action = #selector(refresh)
        status.textColor = .secondaryLabelColor
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("Saved secrets")
        for (id, title, width) in [("name", "Secret", 250.0), ("sync", "iCloud Sync", 100.0),
                                   ("locked", "Available When Locked", 180.0), ("created", "Created", 110.0), ("modified", "Modified", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.minWidth = 80
            table.addTableColumn(column)
        }
        scroll.configure(table: table)
        view.orientation = .vertical
        view.alignment = .leading
        view.addArrangedSubview(scroll)
        view.addArrangedSubview(status)
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
    }

    @objc private func add() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Add Secret"
        alert.informativeText = "Enter the service and account you will use with keyring get."
        alert.addButton(withTitle: "Add"); alert.addButton(withTitle: "Cancel")
        let service = NSTextField(), name = NSTextField(), value = NSSecureTextField()
        service.placeholderString = "Service"; service.setAccessibilityLabel("Service")
        name.placeholderString = "Account"; name.setAccessibilityLabel("Account")
        value.placeholderString = "Value"; value.setAccessibilityLabel("Secret value")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 96))
        service.frame = NSRect(x: 0, y: 68, width: 320, height: 24)
        name.frame = NSRect(x: 0, y: 36, width: 320, height: 24)
        value.frame = NSRect(x: 0, y: 4, width: 320, height: 24)
        fields.addSubview(service); service.nextKeyView = name
        fields.addSubview(name); fields.addSubview(value); name.nextKeyView = value
        alert.accessoryView = fields; alert.window.initialFirstResponder = service
        alert.beginSheetModal(for: window) { [weak self] result in
            defer { value.stringValue = "" }
            guard result == .alertFirstButtonReturn else { return }
            peer.addKeyringEntry(service.stringValue, account: name.stringValue, value: value.stringValue) { error in
                Task { @MainActor in
                    guard let self else { return }
                    if let error { self.setStatus(error) }
                    else { self.loading = false; self.refresh() }
                }
            }
        }
    }

    private func setStatus(_ message: String?) {
        status.stringValue = message ?? ""
        status.isHidden = message == nil
    }

    func invalidate() {
        request = UUID(); loading = false; records = []; scroll.reloadData(); publishSelection()
        setStatus("Secrets unavailable. Reconnect the helper to refresh.")
    }

    @objc func refresh() {
        guard !loading, let peer = peer() else { return }
        let id = UUID(); request = id; loading = true
        setStatus("Loading secrets…")
        peer.keyringSummaries { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.loading = false
                let row = self.table.selectedRow
                let selected = self.records.indices.contains(row) ? self.records[row].name : nil
                if let data, data.count <= 4 * 1024 * 1024,
                   let records = try? JSONDecoder().decode([SecretSummary].self, from: data) {
                    self.records = records
                    self.setStatus(records.isEmpty ? "No saved secrets." : nil)
                } else {
                    self.records = []
                    self.setStatus(error ?? "Secrets unavailable.")
                }
                self.scroll.reloadData(selecting: self.records.firstIndex { $0.name == selected } ?? 0)
                self.publishSelection()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = records[row]
        let value: String
        switch tableColumn?.identifier.rawValue {
        case "name": value = "keyring/" + record.name
        case "sync": value = record.iCloudSync
        case "locked": value = record.availableWhenLocked
        case "created": value = record.created?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
        case "modified": value = record.modified?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
        default: return nil
        }
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail; label.toolTip = value
        let cell = NSTableCellView()
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label); cell.textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
