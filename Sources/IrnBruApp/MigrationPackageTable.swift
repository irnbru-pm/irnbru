import AppKit

enum MigrationCleanup: Int, Codable {
    case keep, uninstall, trash

    var title: String {
        switch self {
        case .keep: "Do Nothing"
        case .uninstall: "Uninstall Migrated Packages"
        case .trash: "Move Homebrew to Trash"
        }
    }
}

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
        self.boxes = boxes.sorted { $0.title < $1.title }
        let height = min(332, 18 + 24 * boxes.count)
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

    private let popup = NSPopUpButton()
    private let note = NSTextField(wrappingLabelWithString: "")
    private var includesGoogleCloud = false
    var cleanup: MigrationCleanup {
        MigrationCleanup(rawValue: popup.selectedTag()) ?? .keep
    }

    func addCleanupMenu(selection: MigrationCleanup, canTrash: Bool, includesGoogleCloud: Bool) {
        self.includesGoogleCloud = includesGoogleCloud
        var choices: [MigrationCleanup] = [.keep, .uninstall]
        if canTrash { choices.append(.trash) }
        for choice in choices {
            popup.addItem(withTitle: choice.title)
            popup.lastItem?.tag = choice.rawValue
        }
        popup.selectItem(withTag: choices.contains(selection) ? selection.rawValue : MigrationCleanup.keep.rawValue)
        popup.target = self
        popup.action = #selector(updateNote)
        popup.setAccessibilityLabel("After migration")
        let row = NSStackView(views: [NSTextField(labelWithString: "After migration"), popup])
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = frame.width - 12
        note.widthAnchor.constraint(equalToConstant: note.preferredMaxLayoutWidth).isActive = true
        note.heightAnchor.constraint(equalToConstant: ceil(note.font!.boundingRectForFont.height) * 2).isActive = true
        updateNote()
        let option = NSStackView(views: [row, note])
        option.orientation = .vertical
        option.alignment = .leading
        option.spacing = 4
        option.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 4, right: 6)
        addArrangedSubview(option)
        option.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        frame.size.height += option.fittingSize.height
    }

    @objc private func updateNote() {
        switch cleanup {
        case .keep:
            note.stringValue = "Leave your Homebrew installation untouched."
        case .uninstall:
            note.stringValue = "Run brew rm on successfully migrated packages and their unused dependencies."
                + (includesGoogleCloud ? " Removing Google Cloud CLI also removes its companion tools." : "")
        case .trash:
            note.stringValue = "Move /opt/homebrew to Trash after migration succeeds. You’ll confirm separately if anything is skipped or needs manual migration."
        }
        popup.setAccessibilityHelp(note.stringValue)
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
