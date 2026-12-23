import AppKit
import IrnBruInstallation

@MainActor final class MigrationReportView: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    struct Row {
        let name: String
        let detail: String
        let symbol: String
        let color: NSColor
    }

    private let sections: [(title: String, rows: [Row])]
    let tabs: NSSegmentedControl
    let table = NSTableView()
    var rows: [Row] { sections[tabs.selectedSegment].rows }

    init(installed: Set<String>, skipped: Set<String>, failures: [String: String],
         manual: [String], cleanup: [String], removed: Set<String>) {
        var sections: [(String, [Row])] = []
        let failed = failures.keys.sorted().map { name in
            Row(name: name, detail: MigrationCheck.reason(for: name, failure: failures[name]),
                symbol: "exclamationmark.triangle.fill", color: .systemOrange)
        }
        let manualRows = manual.map { note in
            let parts = note.components(separatedBy: " — ")
            let cask = parts.count == 2 && parts[1].hasSuffix("cask")
            let kind = parts.last == "unsupported .pkg cask" ? ".pkg cask" : "cask"
            return Row(name: cask ? parts[0] : note,
                       detail: cask ? "Unsupported \(kind). Kept in Homebrew." : "",
                       symbol: "minus.circle", color: .secondaryLabelColor)
        }
        if !failed.isEmpty { sections.append(("Needs attention (\(failed.count))", failed)) }
        if !installed.isEmpty {
            var hardened: [Row] = [], standard: [Row] = []
            for name in installed.sorted() {
                if let tool = ManagedPackage(installName: name), tool != .jq {
                    hardened.append(Row(name: name, detail: "Hardened tool · " + tool.command,
                                        symbol: "checkmark.shield.fill", color: .systemGreen))
                } else {
                    standard.append(Row(name: name, detail: "", symbol: "checkmark.circle.fill", color: .systemGreen))
                }
            }
            sections.append(("Installed (\(installed.count))", hardened + standard))
        }
        let skippedRows = skipped.sorted().map {
            Row(name: $0, detail: "", symbol: "minus.circle", color: .secondaryLabelColor)
        } + manualRows
        if !skippedRows.isEmpty { sections.append(("Skipped (\(skippedRows.count))", skippedRows)) }
        let notes = cleanup.map { Row(name: $0, detail: "", symbol: "info.circle", color: .secondaryLabelColor) }
        let uninstalled = removed.sorted().map {
            Row(name: $0, detail: "Removed from Homebrew", symbol: "checkmark.circle", color: .secondaryLabelColor)
        }
        if !notes.isEmpty || !uninstalled.isEmpty { sections.append(("Cleanup", notes + uninstalled)) }
        self.sections = sections
        tabs = NSSegmentedControl(labels: sections.map(\.0), trackingMode: .selectOne, target: nil, action: nil)
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 10
        tabs.target = self
        tabs.action = #selector(selectSection)
        tabs.selectedSegment = 0
        tabs.controlSize = .large
        tabs.selectedSegmentBezelColor = .systemOrange
        tabs.segmentDistribution = .fillProportionally
        tabs.setAccessibilityLabel("Migration results")
        if sections.count > 1 {
            addArrangedSubview(tabs)
            tabs.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        } else {
            let title = NSTextField(labelWithString: sections[0].0)
            title.font = .systemFont(ofSize: 13, weight: .semibold)
            addArrangedSubview(title)
        }
        let column = NSTableColumn(identifier: .init("result"))
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.headerView = nil
        table.intercellSpacing = .zero
        table.style = .plain
        table.backgroundColor = .clear
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 12
        scroll.layer?.masksToBounds = true
        scroll.documentView = table
        addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: min(failed.isEmpty ? 294 : 250, CGFloat(sections.map { $0.1.count }.max() ?? 1) * 54 + 4)).isActive = true
        selectSection()
    }

    required init?(coder: NSCoder) { nil }

    @objc private func selectSection() {
        table.setAccessibilityLabel(sections[tabs.selectedSegment].title)
        table.reloadData()
        table.scroll(.zero)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        let item = rows[row]
        // Leave room for the icon, insets and a non-overlay scroll bar.
        let width = max(400, tableView.bounds.width - 54)
        func height(_ text: String, font: NSFont) -> CGFloat {
            ceil((text as NSString).boundingRect(with: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude),
                                                options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                attributes: [.font: font]).height)
        }
        let title = height(item.name, font: .systemFont(ofSize: 13, weight: item.detail.isEmpty ? .regular : .semibold))
        let detail = item.detail.isEmpty ? 0 : 2 + height(item.detail, font: .systemFont(ofSize: 12))
        return title + detail + 20
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NSTableRowView()
        view.backgroundColor = NSColor.labelColor.withAlphaComponent(row.isMultiple(of: 2) ? 0.035 : 0.065)
        return view
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let icon = NSImageView(image: NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil)!)
        icon.contentTintColor = item.color
        icon.widthAnchor.constraint(equalToConstant: 18).isActive = true
        let name = NSTextField(wrappingLabelWithString: item.name)
        name.font = .systemFont(ofSize: 13, weight: item.detail.isEmpty ? .regular : .semibold)
        let labels = NSStackView(views: [name])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        if !item.detail.isEmpty {
            let detail = NSTextField(wrappingLabelWithString: item.detail)
            detail.textColor = .secondaryLabelColor
            detail.font = .systemFont(ofSize: 12)
            labels.addArrangedSubview(detail)
        }
        for label in labels.arrangedSubviews {
            label.widthAnchor.constraint(equalTo: labels.widthAnchor).isActive = true
            label.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        let line = NSStackView(views: [icon, labels])
        line.edgeInsets = NSEdgeInsets(top: 9, left: 10, bottom: 9, right: 10)
        line.spacing = 9
        return line
    }
}
