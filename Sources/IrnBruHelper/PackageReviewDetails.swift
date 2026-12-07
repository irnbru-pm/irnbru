import AppKit
import IrnBruInstallation
import IrnBruUI

/// Fixed-height, reusable rows keep large installation manifests out of text layout.
@MainActor final class PackageReviewDetails: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private var hookButtons: [String: NSButton] = [:]
    var selectedHooks: [String] { hookButtons.filter { $0.value.state == .on }.keys.sorted() }
    let table = NSTableView()
    let tabs: NSSegmentedControl
    private let packageNames: [String]
    var packageCount: Int { packageNames.count }
    let installedNames: Set<String>
    private let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
    private let sourceLinks: Set<String>
    private let sections: [[String]]
    private var rows: [String] { sections[tabs.selectedSegment] }

    init(review: BottleReview?, managed: [ManagedPackage] = [], installing: Bool = false) {
        let bottles = review?.packages ?? []
        let requested = Set(review?.requested.components(separatedBy: "\n") ?? [])
        let previous = Dictionary((review?.previous ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        let installed = installing && review?.rustChannel == nil && review?.npmPackageName == nil ? Set(bottles.filter { previous[$0.name]?.version == $0.version }.map(\.name)) : []
        installedNames = installed
        let batch = installing && managed.count + bottles.count > 1
        let ordered = batch ? bottles.filter { requested.contains($0.name) } + bottles.filter { !requested.contains($0.name) } : bottles
        let visible = ordered.filter { !installed.contains($0.name) }
        packageNames = managed.map { $0 == .aws ? "awscli" : $0.rawValue } + visible.map(\.name)
        let packageRows = managed.map { "\($0.name)    \($0.candidate!.version)    ·    \($0.source)" } + visible.map { package in
            let role = batch ? (requested.contains(package.name) ? "    ·    Requested" : "    ·    Dependency") : ""
            return "\(review?.npmPackageName ?? package.name)    \(previous[package.name].map { $0.version + " → " } ?? "")\(package.version)\(role)"
        }
        let paths = managed.map(\.command) + (review?.destinations ?? []) + (review?.removedDestinations ?? []).map { "Remove link: \($0)" }
        let verification = managed.map { "\($0.name) · Candidate: \($0.candidate!.digest)" } + (review.map { ["Approval: \($0.digest)"] } ?? [])
        let formulae = (review?.formulaReviews ?? [:]).sorted { $0.key < $1.key }
        sourceLinks = Set(formulae.map { $0.value.source_url })
        sections = [packageRows, paths + (review?.resolved == true ? ["Bottle paths are determined during preparation after approval; publication remains confined to /opt/bru."] : []),
            verification + ordered.flatMap { package in
                ["\(package.name) · \(review?.removing == true ? "Removed generation" : (review?.npmPackageName != nil || review?.rustChannel != nil) ? "Prepared tree SHA-256" : "Bottle SHA-256"): \(package.bottleDigest)",
                 "\(package.name) · Generation: \(review?.resolved == true ? "prepared after approval" : package.generation)",
                 "\(package.name) · Previous generation: \(previous[package.name]?.generation ?? "not installed")"]
            }] + (formulae.isEmpty ? [] : [formulae.flatMap { name, evidence in
                [name, evidence.source_url] + evidence.source.components(separatedBy: "\n")
            }, (review?.formulaFiles ?? [:]).sorted { $0.key < $1.key }.flatMap { name, files in
                [name] + files
            }])
        tabs = NSSegmentedControl(labels: ["Packages (\(packageRows.count))", "Paths (\(paths.count))", "Verification"] + (formulae.isEmpty ? [] : ["Formula source", "Staged files"]), trackingMode: .selectOne, target: nil, action: nil)
        let downloads = formulae.flatMap { name, evidence in
            evidence.downloads.map { download in
                name + "\n" + download.urls.joined(separator: " → ") + "\nSHA-256 " + download.sha256
            }
        }
        let notices = downloads + managed.map { "\($0.name) includes the credential-aware \($0.rawValue) integration." } + (review?.preparationNotices ?? [])
        let hooks = review?.postInstallHooks ?? [:]
        let baseHeight: CGFloat = notices.isEmpty ? 360 : 510
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: baseHeight + (hooks.isEmpty ? 0 : 116)))
        if !hooks.isEmpty {
            let scroll = NSScrollView(frame: NSRect(x: 0, y: baseHeight, width: 600, height: 112))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            let stack = NSStackView()
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
            for (name, source) in hooks.sorted(by: { $0.key < $1.key }) {
                let label = "Run post-install for " + name
                let button = NSButton(checkboxWithTitle: label, target: nil, action: nil)
                button.state = .off
                hookButtons[name] = button
                stack.addArrangedSubview(button)
                let text = NSTextField(labelWithString: source)
                text.isSelectable = true
                text.maximumNumberOfLines = 0
                text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
                text.setAccessibilityLabel(label + " source")
                stack.addArrangedSubview(text)
            }
            stack.frame.size = stack.fittingSize
            scroll.documentView = stack
            stack.scroll(NSPoint(x: 0, y: stack.bounds.maxY))
            addSubview(scroll)
        }
        if !notices.isEmpty {
            let heading = NSTextField(labelWithString: review?.removing == true ? "Uninstall notes" : "Installation notes")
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
            text.setAccessibilityLabel("Installation notes")
            addSubview(noticeScroll)
        }
        if review?.resolved == true { tabs.setLabel("Destination", forSegment: 1) }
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
        table.target = self; table.doubleAction = #selector(openFormulaSource)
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
        if let index = packageNames.firstIndex(where: { requested.contains($0) }) ?? packageNames.indices.first {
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
        let isLink = tabs.selectedSegment == 3 && sourceLinks.contains(rows[row])
        label.textColor = isLink ? .linkColor : .labelColor
        label.toolTip = isLink ? "Double-click to open the pinned formula on GitHub" : rows[row]
        return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        information.show(package: tabs.selectedSegment == 0 && table.selectedRow >= 0 ? packageNames[table.selectedRow] : nil)
    }
    @objc private func changeSection() {
        information.isHidden = tabs.selectedSegment != 0
        table.deselectAll(nil)
        table.setAccessibilityLabel(["Installation packages", "Installation paths", "Installation verification", "Pinned formula source", "Staged formula files"][tabs.selectedSegment])
        table.tableColumns.first?.width = max(600, CGFloat(rows.map { $0.utf16.count }.max() ?? 0) * 8 + 24)
        table.reloadData()
        table.scrollRowToVisible(0)
    }
    @objc private func openFormulaSource() {
        let row = table.clickedRow
        guard tabs.selectedSegment == 3, rows.indices.contains(row), sourceLinks.contains(rows[row]),
              let url = URL(string: rows[row]) else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func copyRows() {
        let selection = table.selectedRowIndexes
        guard !selection.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selection.map { rows[$0] }.joined(separator: "\n"), forType: .string)
    }
}
