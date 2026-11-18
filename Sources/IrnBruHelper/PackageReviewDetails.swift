import AppKit
import IrnBruInstallation
import IrnBruUI

/// Fixed-height, reusable rows keep large installation manifests out of text layout.
@MainActor final class PackageReviewDetails: NSView, NSTableViewDataSource, NSTableViewDelegate {
    let table = NSTableView()
    let tabs: NSSegmentedControl
    private let packages: [BottleReview.Package]
    private let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
    private let sections: [[String]]
    private var rows: [String] { sections[tabs.selectedSegment] }

    init(review: BottleReview) {
        packages = review.packages
        let previous = Dictionary(review.previous.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        sections = [
            review.packages.map { package in
                "\(package.name)    \(previous[package.name].map { $0.version + " → " } ?? "")\(package.version)"
            },
            review.resolved == true ? ["Public paths are determined during preparation after approval; publication remains confined to /opt/bru."] : review.destinations + review.removedDestinations.map { "Remove link: \($0)" },
            ["Approval: \(review.digest)"] + review.packages.flatMap { package in
                ["\(package.name) · \(review.removing == true ? "Retained generation" : "Bottle SHA-256"): \(package.bottleDigest)",
                 "\(package.name) · Generation: \(review.resolved == true ? "prepared after approval" : package.generation)",
                 "\(package.name) · Previous generation: \(previous[package.name]?.generation ?? "not installed")"]
            }
        ]
        tabs = NSSegmentedControl(labels: ["Packages (\(review.packages.count))", "Paths (\(review.destinations.count + review.removedDestinations.count))", "Verification"], trackingMode: .selectOne, target: nil, action: nil)
        let notices = review.preparationNotices ?? []
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: notices.isEmpty ? 360 : 510))
        if !notices.isEmpty {
            let heading = NSTextField(labelWithString: review.removing == true ? "Uninstall notes" : "Installation notes")
            heading.font = .boldSystemFont(ofSize: 13)
            heading.frame = NSRect(x: 0, y: 486, width: 600, height: 20)
            addSubview(heading)
            let noticeScroll = NSTextView.scrollableTextView()
            noticeScroll.frame = NSRect(x: 0, y: 374, width: 600, height: 106)
            let text = noticeScroll.documentView as! NSTextView
            text.isEditable = false
            text.font = .systemFont(ofSize: 13)
            text.textContainerInset = NSSize(width: 8, height: 8)
            text.string = notices.joined(separator: "\n\n")
            text.setAccessibilityLabel("Manual installation steps")
            addSubview(noticeScroll)
        }
        if review.resolved == true { tabs.setLabel("Destination", forSegment: 1) }
        tabs.selectedSegment = 0
        tabs.target = self; tabs.action = #selector(changeSection)
        tabs.frame = NSRect(x: 0, y: 328, width: 600, height: 28)
        addSubview(tabs)
        let column = NSTableColumn(identifier: .init("detail"))
        column.width = 600
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 25
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("Installation packages")
        let menu = NSMenu()
        let copy = menu.addItem(withTitle: "Copy Selected Rows", action: #selector(copyRows), keyEquivalent: "c")
        copy.target = self
        table.menu = menu
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 100, width: 600, height: 218))
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.documentView = table
        addSubview(scroll)
        addSubview(information)
        if let index = packages.firstIndex(where: { $0.name == review.requested }) ?? packages.indices.first {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("detail")
        let label = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        label.identifier = identifier
        label.font = tabs.selectedSegment == 0 ? .systemFont(ofSize: 13) : .monospacedSystemFont(ofSize: 11, weight: .regular)
        label.lineBreakMode = .byClipping
        label.stringValue = rows[row]
        label.toolTip = rows[row]
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        information.show(package: tabs.selectedSegment == 0 && table.selectedRow >= 0 ? packages[table.selectedRow].name : nil)
    }
    @objc private func changeSection() {
        information.isHidden = tabs.selectedSegment != 0
        table.deselectAll(nil)
        table.setAccessibilityLabel(["Installation packages", "Installation paths", "Installation verification"][tabs.selectedSegment])
        table.tableColumns.first?.width = max(600, CGFloat(rows.map { $0.utf16.count }.max() ?? 0) * 8 + 24)
        table.reloadData()
        table.scrollRowToVisible(0)
    }
    @objc private func copyRows() {
        let selection = table.selectedRowIndexes
        guard !selection.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selection.map { rows[$0] }.joined(separator: "\n"), forType: .string)
    }
}
