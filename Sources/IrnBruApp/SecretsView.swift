import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class SecretsView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Loading credentials…")
    private let peer: () -> EngineService?
    private var records: [SecretSummary] = []
    private var request = UUID()
    private var loading = false

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        let refresh = NSButton(title: "Refresh", target: self, action: #selector(refresh))
        table.dataSource = self; table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("Saved credentials")
        for (id, title, width) in [("name", "Credential", 250.0), ("sync", "iCloud Sync", 100.0),
                                   ("locked", "Available When Locked", 180.0), ("created", "Created", 110.0), ("modified", "Modified", 110.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            column.title = title; column.width = width; column.minWidth = 80
            table.addTableColumn(column)
        }
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder; scroll.documentView = table
        for item in [refresh, scroll, status] { view.addArrangedSubview(item) }
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: view.widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: 400),
        ])
    }

    func invalidate() {
        request = UUID(); loading = false; records = []; table.reloadData()
        status.stringValue = "Credentials unavailable. Reconnect the helper to refresh."
    }

    @objc func refresh() {
        guard !loading, let peer = peer() else { return }
        let id = UUID(); request = id; loading = true
        status.stringValue = "Loading credentials…"
        peer.secretSummaries { [weak self] data, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.loading = false
                if let data, data.count <= 4 * 1024 * 1024,
                   let records = try? JSONDecoder().decode([SecretSummary].self, from: data) {
                    self.records = records
                    self.status.stringValue = records.isEmpty ? "No saved credentials." : "Settings for saved credentials. Locked access requires the first unlock after restarting your Mac."
                } else {
                    self.records = []
                    self.status.stringValue = error ?? "Credentials unavailable."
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
        case "name": value = record.name
        case "sync": value = record.syncEnabled.map { $0 ? "Yes" : "No" } ?? "Unknown"
        case "locked": value = record.availableWhenLocked
        case "created": value = record.created?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
        case "modified": value = record.modified?.formatted(date: .abbreviated, time: .omitted) ?? "Unknown"
        default: return nil
        }
        let label = NSTextField(labelWithString: value)
        label.lineBreakMode = .byTruncatingTail; label.toolTip = value
        return label
    }
}
