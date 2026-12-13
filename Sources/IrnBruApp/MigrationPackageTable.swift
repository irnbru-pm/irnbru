import AppKit

@MainActor final class MigrationPackageTable: NSStackView, NSTableViewDataSource, NSTableViewDelegate {
    // Give the sheet a visible initial focus target. Focusing the tall document
    // table on presentation makes AppKit scroll toward its center.
    override var acceptsFirstResponder: Bool { true }

    private let boxes: [NSButton]
    private static let descriptions: [String: String] = {
        var result: [String: String] = [:]
        for package in (try? PackageCatalog.local().packages) ?? [] { result[package.name] = package.desc }
        return result
    }()

    init(boxes: [NSButton], footer: NSStackView) {
        self.boxes = boxes
        let height = min(260, 18 + 24 * boxes.count)
        super.init(frame: NSRect(x: 0, y: 0, width: 480, height: height + 32))
        orientation = .vertical
        spacing = 0
        let table = NSTableView()
        table.rowHeight = 22
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Packages to migrate")
        for (title, width) in [("Package", 150.0), ("Description", 310.0)] {
            let column = NSTableColumn(identifier: .init(title))
            column.title = title
            column.headerCell.controlSize = .small
            column.headerCell.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
            column.width = width
            table.addTableColumn(column)
        }
        table.headerView?.frame.size.height = 18
        table.delegate = self
        table.dataSource = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.documentView = table
        addArrangedSubview(scroll)
        addArrangedSubview(footer)
        footer.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalTo: widthAnchor),
            scroll.heightAnchor.constraint(equalToConstant: CGFloat(height)),
            footer.widthAnchor.constraint(equalTo: widthAnchor)
        ])
    }

    func addTrashOption(_ checkbox: NSButton, blocker: String?) {
        let condition = blocker.map { "Homebrew must stay in place. " + $0 } ?? "Requires a successful migration of all packages."
        let note = NSTextField(wrappingLabelWithString: condition + " If you keep Homebrew, some apps may use its tools instead of IrnBru’s. You’re responsible for putting /opt/bru/bin first in PATH and updating app settings.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = frame.width - 34
        let option = NSStackView(views: [checkbox, note])
        option.orientation = .vertical
        option.alignment = .leading
        option.spacing = 4
        option.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        note.widthAnchor.constraint(equalToConstant: note.preferredMaxLayoutWidth).isActive = true
        addArrangedSubview(option)
        option.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        frame.size.height += option.fittingSize.height
    }

    required init?(coder: NSCoder) { nil }
    func numberOfRows(in tableView: NSTableView) -> Int { boxes.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let box = boxes[row]
        if tableColumn === tableView.tableColumns.first { return box }
        let description = Self.descriptions[box.title] ?? "Description unavailable"
        let cell = NSTextField(labelWithString: description)
        cell.lineBreakMode = .byTruncatingTail
        cell.toolTip = description
        return cell
    }
}
