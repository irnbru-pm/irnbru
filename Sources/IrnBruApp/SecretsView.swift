import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class SecretsView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSView()
    let addItem = NSToolbarItem(itemIdentifier: .init("AddSecret"))
    let refreshItem = NSToolbarItem(itemIdentifier: .init("RefreshCredentials"))
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Loading secrets…")
    private lazy var collapsedStatusHeight = status.heightAnchor.constraint(equalToConstant: 0)
    private let peer: () -> EngineService?
    private var githubLabels: [String: Set<String>] = [:]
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
        for (id, title, width) in [("name", "Secret", 250.0), ("owner", "Owner", 140.0), ("sync", "iCloud Sync", 100.0),
                                   ("locked", "Available When Locked", 180.0), ("created", "Created", 110.0), ("modified", "Modified", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.minWidth = 80
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder; scroll.documentView = table
        view.addSubview(scroll); view.addSubview(status)
        status.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            status.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            status.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            status.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    @objc private func add() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Add Secret"
        alert.informativeText = "Use letters, digits and underscores in the name. Start with a letter or underscore."
        alert.addButton(withTitle: "Add"); alert.addButton(withTitle: "Cancel")
        let name = NSTextField(), value = NSSecureTextField()
        name.placeholderString = "Name"; name.setAccessibilityLabel("Secret name")
        value.placeholderString = "Value"; value.setAccessibilityLabel("Secret value")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 64))
        name.frame = NSRect(x: 0, y: 36, width: 320, height: 24)
        value.frame = NSRect(x: 0, y: 4, width: 320, height: 24)
        fields.addSubview(name); fields.addSubview(value); name.nextKeyView = value
        alert.accessoryView = fields; alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] result in
            defer { value.stringValue = "" }
            guard result == .alertFirstButtonReturn else { return }
            peer.addSecret(name.stringValue, value: value.stringValue) { error in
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
        collapsedStatusHeight.isActive = message == nil
    }

    func invalidate() {
        request = UUID(); loading = false; records = []; table.reloadData()
        setStatus("Secrets unavailable. Reconnect the helper to refresh.")
    }

    @objc func refresh() {
        guard !loading, let peer = peer() else { return }
        let id = UUID(); request = id; loading = true
        setStatus("Loading secrets…")
        peer.secretSummaries { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.loading = false
                if let data, data.count <= 4 * 1024 * 1024,
                   let records = try? JSONDecoder().decode([SecretSummary].self, from: data) {
                    self.githubLabels = records.contains { $0.owner == CredentialTool.gh.title } ? HomebrewCredentialMigration.githubAccountLabels() : [:]
                    self.records = records
                    self.setStatus(records.isEmpty ? "No saved secrets." : nil)
                } else {
                    self.records = []
                    self.setStatus(error ?? "Secrets unavailable.")
                }
                self.table.reloadData()
            }
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let record = records[row]
        let value: String
        switch tableColumn?.identifier.rawValue {
        case "name":
            if record.owner == CredentialTool.gh.title, let labels = githubLabels[record.name], labels.count == 1, let label = labels.first {
                value = label
            } else { value = record.displayName ?? record.name }
        case "owner": value = record.owner ?? "—"
        case "sync": value = record.syncEnabled.map { $0 ? "Yes" : "No" } ?? "Unknown"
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
