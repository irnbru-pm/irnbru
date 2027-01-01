import AppKit
import IrnBruInstallation
import IrnBruUI

/// Fixed-height, reusable rows keep large installation manifests out of text layout.
@MainActor final class PackageReviewDetails: NSView, NSTableViewDataSource, NSTableViewDelegate {
    static let width = ApprovalLayout.reviewWidth - 2 * ApprovalLayout.margin
    private var hookButtons: [String: NSButton] = [:]
    var selectedHooks: [String] { hookButtons.filter { $0.value.state == .on }.keys.sorted() }
    let table = NSTableView()
    let tabs: NSSegmentedControl
    let packageCount: Int
    let installedNames: Set<String>
    let compactSummary: String?
    private let sourceLinks: Set<String>
    private let fields: [[String]]
    private let packageColumns: [NSTableColumn]
    private let header = NSTableHeaderView()
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private let highlightedRows: Set<Int>
    private let sections: [[String]]
    private var rows: [String] { sections[tabs.selectedSegment] }

    init(review: BottleReview?, managed: [ManagedPackage] = [], catalogs: [ManagedPackage: Catalog] = [:], installing: Bool = false, proposedCommands: [String: Set<String>] = [:]) {
        let rustChannel = review?.rustChannel
        let bottles = review?.packages ?? []
        let requested = Set(review?.requested.components(separatedBy: "\n") ?? [])
        let previous = Dictionary((review?.previous ?? []).map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        // Only hide reuse corroborated by the installed inventory. A same-version
        // rebuild can still require a download and a fresh approval.
        let retained = Set(bottles.filter {
            $0.retained == true && previous[$0.name]?.version == $0.version && $0.formula == nil
        }.map(\.name))
        var installed = retained
        if installing, rustChannel == nil, review?.npmPackageName == nil, review?.goPackagePath == nil, review?.cargoCrateName == nil {
            installed.formUnion(bottles.filter { $0.retained == nil && previous[$0.name]?.version == $0.version }.map(\.name))
        }
        installedNames = installed
        let batch = (installing || review?.resolved == true) && managed.count + bottles.count > 1
        let ordered = batch ? bottles.filter { requested.contains($0.name) } + bottles.filter { !requested.contains($0.name) } : bottles
        let visible = ordered.filter { !installed.contains($0.name) }
        packageCount = managed.count + visible.count
        var highRows = Set<Int>()
        func amount(_ bytes: UInt64) -> String {
            guard let value = Int64(exactly: bytes) else { return "\(bytes) bytes" }
            return ByteCountFormatter.string(fromByteCount: value, countStyle: .binary)
        }
        let managedRows = managed.enumerated().map { index, package in
            guard let candidate = catalogs[package] ?? package.candidate else { return [package.name, "Unavailable", "", package.source] }
            let size = UInt64(candidate.size)
            if size > 512 << 20 { highRows.insert(index) }
            return [package.name, candidate.version, amount(size), package.source]
        }
        func versionChange(_ package: BottleReview.Package) -> String {
            guard let old = previous[package.name]?.version, old != package.version else { return package.version }
            return old + " → " + package.version
        }
        let publishers = TapPublisherReview(review)
        let names = Self.displayNames(visible)
        let fields = managedRows + visible.enumerated().map { index, package in
            let role = batch && !requested.contains(package.name) ? "Dependency" : ""
            var measurements: [String] = []
            var high = false
            if let size = review?.downloadSize, size.inputs == nil, size.package == package.name {
                high = size.limit > 512 << 20
                measurements.append("Download up to " + amount(size.limit))
            } else if let bytes = package.downloadBytes {
                high = bytes > 512 << 20
                measurements.append(amount(bytes))
            } else if review?.resolved == true {
                measurements.append("Unknown")
            }
            if let bytes = package.stagedBytes, let count = package.entryCount {
                high = high || bytes > 1 << 30 || count > 32_000
                let staged = rustChannel == nil ? " staged, " : " staged toolchain, "
                measurements.append(amount(bytes) + staged + count.formatted() + " entries")
            }
            if high { highRows.insert(managed.count + index) }
            let usage = (high ? "Large · " : "") + measurements.joined(separator: " · ")
            let name = rustChannel.map { "Rust (\($0))" } ?? package.goPackagePath ?? review?.npmPackageName ?? review?.cargoCrateName ?? publishers?.items[package.name]?.name ?? names[package.name] ?? package.name
            let version = versionChange(package)
            return [name, version, usage, role]
        }
        self.fields = fields
        let packageRows = fields.map { $0.joined(separator: "\t").trimmingCharacters(in: .whitespaces) }
        let sizeTitle = review?.resolved == true || !managed.isEmpty ? "Download" : "Size"
        packageColumns = Self.columns(fields, sizeTitle: sizeTitle)
        let summary: String?
        let summaryHigh: Bool
        if let offer = review?.downloadSize, offer.inputs == nil {
            summary = "Download up to " + amount(offer.limit)
            summaryHigh = offer.limit > 512 << 20
        } else if (packageRows.count > 1 || !retained.isEmpty) && (review?.resolved == true || !managed.isEmpty) {
            let sizes = managed.compactMap { (catalogs[$0] ?? $0.candidate).map { UInt64($0.size) } } + visible.compactMap(\.downloadBytes)
            let unknown = packageRows.count - sizes.count
            // An untrusted Content-Length can be any UInt64.
            let total = sizes.reduce(UInt64(0)) { sum, bytes in
                let (value, overflow) = sum.addingReportingOverflow(bytes)
                return overflow ? .max : value
            }
            var parts = [String]()
            if !sizes.isEmpty { parts.append(amount(total)) }
            if unknown > 0 { parts.append("\(unknown) unknown " + (unknown == 1 ? "size" : "sizes")) }
            if !installing && !retained.isEmpty { parts.append("\(retained.count) already installed") }
            summary = parts.isEmpty ? nil : "Primary downloads: " + parts.joined(separator: " · ")
            summaryHigh = total > 512 << 20
        } else {
            summary = nil
            summaryHigh = false
        }
        highlightedRows = highRows
        let commandPaths = proposedCommands.sorted { $0.key < $1.key }.flatMap { name, commands in
            commands.sorted().map { "/opt/bru/" + $0 + " · " + (SandboxedFormula.qualifiedName(for: name) ?? name) }
        }
        let paths = commandPaths + managed.map(\.command) + (review?.destinations ?? []) + (review?.removedDestinations ?? []).map { (review?.cleaning == true ? "Delete directory: " : "Remove link: ") + $0 }
        let verification = managed.flatMap { ["\($0.name) · IrnBru credential integration for \($0.rawValue)", "\($0.name) · Candidate: \((catalogs[$0] ?? $0.candidate)?.digest ?? "Unavailable")"] } + (review.map { ["Approval: \($0.digest)"] } ?? [])
        let formulae = (review?.formulaReviews ?? [:]).sorted { $0.key < $1.key }
        sourceLinks = Set(formulae.map { $0.value.source_url })
        let preview = (review?.formulaSources ?? [:]).sorted { $0.key < $1.key }.flatMap { name, source in
            [name] + source.components(separatedBy: "\n")
        }
        let downloads = formulae.flatMap { name, evidence in
            evidence.downloads.flatMap { download in
                ["\(name) · Download: " + download.urls.joined(separator: " → "),
                 "\(name) · SHA-256: " + download.sha256]
            }
        }
        sections = [packageRows, paths + (review?.resolved == true ? ["IrnBru determines file paths under /opt/bru while preparing the approved packages."] : []),
            verification + ordered.flatMap { package in
                let name = package.goPackagePath ?? review?.cargoCrateName ?? package.name
                if review?.cleaning == true {
                    return ["\(name) \(package.version) · Receipt SHA-256: \(package.bottleDigest)"]
                }
                let inputs = Self.verificationRows(package.plannedInputs, name: name, kind: "Download", digest: package.bottleDigest)
                let tools = Self.verificationRows(package.buildInputs, name: name, kind: "Build dependency", digest: package.bottleDigest)
                var provenance: [String] = []
                if let item = publishers?.items[package.name] { provenance.append(item.message) }
                if let commit = review?.formulaReviews?[package.name]?.git_revision {
                    provenance.append("\(name) · Git commit: \(commit)")
                }
                if let formula = package.formula {
                    provenance.append("\(name) · Formula commit: \(formula.commit)")
                    if package.plannedInputs?.contains(where: { $0.url == formula.url }) != true {
                        provenance.append("\(name) · Download: \(formula.url)")
                    }
                }
                return provenance + ["\(name) · \(review?.removing == true ? "Removed generation" : (package.name.hasPrefix("uv-python@") || package.goPackagePath != nil || review?.cargoCrateName != nil || review?.npmPackageName != nil || review?.rustChannel != nil) ? "Prepared tree SHA-256" : (package.bottleDigest.count == 40 ? "Git commit" : "Bottle SHA-256")): \(package.bottleDigest)",
                 "\(name) · Generation: \(retained.contains(package.name) ? "already installed" : review?.resolved == true ? "prepared after approval" : package.generation)",
                 "\(name) · Previous generation: \(previous[package.name]?.generation ?? "not installed")"]
                    + inputs + tools
            } + downloads] + (formulae.isEmpty ? (preview.isEmpty ? [] : [preview]) : [formulae.flatMap { name, evidence in
                [name, evidence.source_url] + evidence.source.components(separatedBy: "\n")
            }, (review?.formulaFiles ?? [:]).sorted { $0.key < $1.key }.flatMap { name, files in
                [name] + files
            }])
        tabs = NSSegmentedControl(labels: ["Packages", "Paths (\(paths.count))", "Verification"] + (formulae.isEmpty ? (preview.isEmpty ? [] : ["Formula source"]) : ["Formula source", "Staged files"]), trackingMode: .selectOne, target: nil, action: nil)
        var notices = (review?.preparationNotices ?? []).map { notice in
            guard let separator = notice.firstIndex(of: ":"), let name = names[String(notice[..<separator])] else { return notice }
            return name + notice[separator...]
        }
        if let skipped = review?.skippedPackages {
            notices.insert(contentsOf: skipped.sorted { $0.key < $1.key }.map { "Skipped \($0.key) — \($0.value)" }, at: 0)
        }
        if !commandPaths.isEmpty {
            notices.insert("Install these commands without another prompt if the prepared files match:\n" + commandPaths.joined(separator: "\n"), at: 0)
        }
        let hooks = review?.postInstallHooks ?? [:]
        // Only collapse a routine, fully identified download. Warnings, optional
        // scripts and choices about additional access must remain visible.
        if let review, review.resolved == true, review.downloadSize == nil,
           review.removing != true, review.running?.isEmpty != false, rustChannel == nil,
           review.npmPackageName == nil, review.cargoCrateName == nil, review.goPackagePath == nil,
           managed.isEmpty, visible.count == 1, let package = visible.first,
           review.requested == package.name, installed.isEmpty, highRows.isEmpty,
           publishers == nil, package.formula == nil, package.stagedBytes == nil, notices.isEmpty, hooks.isEmpty,
           formulae.isEmpty, preview.isEmpty, review.removedDestinations.isEmpty {
            compactSummary = [versionChange(package), package.downloadBytes.map { amount($0) + " download" }]
                .compactMap { $0 }.joined(separator: "   ·   ")
        } else {
            compactSummary = nil
        }
        let width = Self.width
        let visibleRows = min(8, max(compactSummary == nil ? 1 : 4, packageRows.count))
        let tableHeight = CGFloat(visibleRows) * 28 + 30
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        var top: CGFloat = 0
        if !notices.isEmpty {
            let heading = ApprovalLayout.section(review?.cleaning == true ? "Cleanup notes" : review?.removing == true ? "Uninstall notes" : "Installation notes")
            addSubview(heading)
            let noticeScroll = ApprovalTextScrollView(frame: .zero)
            let text = noticeScroll.text
            text.textContainer?.lineFragmentPadding = 2
            text.font = .systemFont(ofSize: 13)
            text.textContainerInset = NSSize(width: 0, height: 3)
            let content = NSMutableAttributedString()
            let prose: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor
            ]
            let shellFont = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            for rawNotice in notices {
                let notice = Self.displayNotice(rawNotice)
                if content.length > 0 { content.append(NSAttributedString(string: "\n\n", attributes: prose)) }
                let parts = notice.split(separator: ":", maxSplits: 1)
                let snippet = parts.count == 2 ? parts[1].dropFirst() : Substring()
                guard snippet.hasPrefix("$ ") || snippet.hasPrefix("# ") else {
                    content.append(NSAttributedString(string: notice, attributes: prose))
                    continue
                }
                content.append(NSAttributedString(string: parts[0] + "\n", attributes: prose))
                for (index, line) in snippet.components(separatedBy: "\n").enumerated() {
                    if index > 0 { content.append(NSAttributedString(string: "\n", attributes: prose)) }
                    let start = content.length
                    content.append(NSAttributedString(string: line, attributes: [
                        .font: shellFont, .foregroundColor: NSColor.labelColor
                    ]))
                    let comment = line.hasPrefix("# ") ? line.startIndex : line.range(of: "  # ")?.lowerBound
                    if let comment {
                        let range = NSRange(comment..<line.endIndex, in: line)
                        content.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                             range: NSRange(location: start + range.location, length: range.length))
                    }
                }
            }
            text.textStorage?.setAttributedString(content)
            text.setAccessibilityLabel("Installation notes")
            let height = ApprovalLayout.textHeight(text, width: width)
            noticeScroll.frame = NSRect(x: 0, y: top + 4, width: width, height: height)
            heading.frame = NSRect(x: 0, y: noticeScroll.frame.maxY + 4, width: width, height: 20)
            top = heading.frame.maxY + 6
            addSubview(noticeScroll)
        }
        if !hooks.isEmpty {
            let scroll = NSScrollView()
            let stack = NSStackView()
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 6
            for (name, source) in hooks.sorted(by: { $0.key < $1.key }) {
                let label = "Run post-install for " + name
                let button = NSButton(checkboxWithTitle: label, target: nil, action: nil)
                button.state = .off
                button.font = .boldSystemFont(ofSize: 13)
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
            scroll.drawsBackground = false
            scroll.hasHorizontalScroller = stack.frame.width > width - 20
            let size = NSScrollView.frameSize(forContentSize: NSSize(width: width - 20, height: stack.frame.height),
                horizontalScrollerClass: scroll.hasHorizontalScroller ? NSScroller.self : nil, verticalScrollerClass: nil, borderType: .noBorder,
                controlSize: .regular, scrollerStyle: NSScroller.preferredScrollerStyle)
            scroll.documentView = stack
            stack.scroll(NSPoint(x: 0, y: stack.bounds.maxY))
            scroll.heightAnchor.constraint(equalToConstant: size.height).isActive = true
            let options = ApprovalLayout.card(scroll, padding: 9)
            ApprovalLayout.tintOption(options)
            options.frame = NSRect(x: 0, y: top + 4, width: width, height: size.height + 20)
            top = options.frame.maxY
            addSubview(options)
        }
        for (heading, body) in Self.formulaSections(visible, names: names).reversed() {
            let label = NSTextField(wrappingLabelWithString: body)
            label.font = .systemFont(ofSize: 13)
            label.isSelectable = true
            label.preferredMaxLayoutWidth = width - 4
            label.frame = NSRect(x: 2, y: top + 4, width: width - 4, height: label.fittingSize.height)
            addSubview(label)
            let title = ApprovalLayout.section(heading)
            title.frame = NSRect(x: 2, y: label.frame.maxY + 2, width: width - 4, height: 20)
            addSubview(title)
            top = title.frame.maxY + 6
        }
        if let summary {
            let label = NSTextField(wrappingLabelWithString: (summaryHigh ? "Large · " : "") + summary)
            label.textColor = summaryHigh ? .systemRed : .secondaryLabelColor
            label.font = .systemFont(ofSize: 12, weight: .semibold)
            label.preferredMaxLayoutWidth = width - 4
            label.frame = NSRect(x: 2, y: top + 4, width: width - 4, height: label.fittingSize.height)
            addSubview(label)
            top = label.frame.maxY + 5
        }
        let tableY = top
        let tabsY = tableY + tableHeight + 4
        frame.size.height = tabsY + 28
        if review?.resolved == true { tabs.setLabel("Destination", forSegment: 1) }
        tabs.selectedSegment = 0
        tabs.target = self; tabs.action = #selector(changeSection)
        tabs.controlSize = .small
        tabs.segmentStyle = .rounded
        tabs.frame = NSRect(x: 0, y: tabsY, width: width, height: 26)
        addSubview(tabs)
        table.style = .plain
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.headerView = header
        for column in packageColumns { table.addTableColumn(column) }
        table.rowHeight = 28
        table.intercellSpacing = NSSize(width: 12, height: 0)
        table.usesAlternatingRowBackgroundColors = packageRows.count > 1
        table.allowsMultipleSelection = true
        table.dataSource = self; table.delegate = self
        table.target = self; table.doubleAction = #selector(openFormulaSource)
        table.setAccessibilityLabel("Installation packages")
        let menu = NSMenu()
        let copy = menu.addItem(withTitle: "Copy Selected Rows", action: #selector(copyRows), keyEquivalent: "c")
        copy.target = self
        table.menu = menu
        let scroll = NSScrollView(frame: NSRect(x: 0, y: tableY, width: width, height: tableHeight))
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        scroll.borderType = .noBorder
        table.style = .plain
        scroll.backgroundColor = ApprovalLayout.inset
        table.backgroundColor = ApprovalLayout.inset
        scroll.wantsLayer = true
        scroll.layer?.cornerRadius = 8
        scroll.layer?.masksToBounds = true
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.documentView = table
        addSubview(scroll)
        for view in subviews { view.autoresizingMask.insert(.width) }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private static func verificationRows(_ inputs: [ReviewedInput]?, name: String, kind: String, digest: String) -> [String] {
        (inputs ?? []).flatMap { input in
            let route = input.origin.map { $0 + " → " + input.url } ?? input.url
            var rows = ["\(name) · \(kind): \(route)"]
            if input.pin != digest { rows.append("\(name) · \(kind) pin: \(input.pin)") }
            return rows
        }
    }

    private static func displayNotice(_ notice: String) -> String {
        // These disclosures are also stored verbatim in package receipts.
        notice
            .replacingOccurrences(of: "Review the staged files and public destinations before publication.",
                                  with: "Review the prepared files and where they’ll be installed on this Mac.")
            .replacingOccurrences(of: "Publish the CLI and shell completions from this tap.",
                                  with: "Install the CLI and shell completions from this tap.")
            .replacingOccurrences(of: "Bru publishes launchers for rustup and the Rust toolchain commands.",
                                  with: "Bru installs launchers for rustup and the Rust toolchain commands.")
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("detail")
        let label: NSTextField
        if let existing = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField {
            label = existing
        } else {
            label = NSTextField(labelWithString: "")
            label.cell = CenteredLabelCell(textCell: "")
            label.isBordered = false
            label.isEditable = false
            label.drawsBackground = false
            label.identifier = identifier
        }
        let index = tabs.selectedSegment == 0 ? tableColumn.flatMap { packageColumns.firstIndex(of: $0) } : nil
        label.font = tabs.selectedSegment != 0 ? .monospacedSystemFont(ofSize: 11, weight: .regular)
            : (index == 1 || index == 2 ? Self.numberFont : .systemFont(ofSize: 13))
        label.lineBreakMode = .byClipping
        label.alignment = index == 2 ? .right : .left
        label.stringValue = index.map { fields[row][$0] } ?? rows[row]
        let isLink = tabs.selectedSegment == 3 && sourceLinks.contains(rows[row])
        label.textColor = tabs.selectedSegment == 0 && highlightedRows.contains(row) ? .systemRed : (isLink ? .irnBruAccentInk : .labelColor)
        label.toolTip = isLink ? "Double-click to open the pinned formula on GitHub" : rows[row]
        return label
    }
    private static func columns(_ fields: [[String]], sizeTitle: String) -> [NSTableColumn] {
        var titles = ["Package", "Version"]
        let hasRole = fields.contains { !$0[3].isEmpty }
        if hasRole || fields.contains(where: { !$0[2].isEmpty }) { titles.append(sizeTitle) }
        if hasRole { titles.append("Role / Source") }
        let columns = titles.enumerated().map { index, title in
            let column = NSTableColumn(identifier: .init(title))
            column.title = title
            if index == 2 { column.headerCell.alignment = .right }
            let font = index == 1 || index == 2 ? numberFont : NSFont.systemFont(ofSize: 13)
            let widest = fields.map { ($0[index] as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
            column.width = ceil(max(widest, column.headerCell.cellSize.width)) + 8
            return column
        }
        let extra = width - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) - columns.reduce(0) { $0 + $1.width + 12 }
        if extra > 0 { columns[0].width += extra }
        return columns
    }

    private static func displayNames(_ packages: [BottleReview.Package]) -> [String: String] {
        let grouped = Dictionary(grouping: packages) { package in
            guard package.formula != nil, let qualified = SandboxedFormula.qualifiedName(for: package.name) else { return package.name }
            return (qualified as NSString).lastPathComponent
        }
        var names = [String: String]()
        for (short, group) in grouped {
            for package in group {
                names[package.name] = group.count == 1 ? short : SandboxedFormula.qualifiedName(for: package.name) ?? package.name
            }
        }
        return names
    }

    private static func formulaSections(_ packages: [BottleReview.Package], names: [String: String]) -> [(String, String)] {
        let formulas = packages.filter { $0.formula != nil }
        guard !formulas.isEmpty else { return [] }
        var policies = [String]()
        for mode in SandboxedFormula.Disclosure.Sandbox.allCases {
            let group = formulas.filter { $0.formula?.sandbox == mode }
            guard !group.isEmpty else { continue }
            let subject = group.count == formulas.count ? "Formulas" : group.compactMap { names[$0.name] }.joined(separator: ", ")
            let action = group.count == 1 && group.count != formulas.count ? " runs" : " run"
            let policy = switch mode {
            case .files: "in a file-only sandbox."
            case .buildTools: "with temporary build tools in an offline sandbox."
            case .xcode: "with the selected Xcode in an offline sandbox."
            }
            policies.append(subject + action + " " + policy)
        }
        policies.append("Formulas may run verified executables from downloads in a separate offline sandbox.")
        struct Source: Hashable {
            let tap: String
            let commit: String
        }
        var groups = [Source: [String]]()
        for package in formulas {
            guard let formula = package.formula, let qualified = SandboxedFormula.qualifiedName(for: package.name) else { continue }
            let source = Source(tap: (qualified as NSString).deletingLastPathComponent, commit: formula.commit)
            groups[source, default: []].append(names[package.name] ?? qualified)
        }
        let sources = groups.sorted { ($0.key.tap, $0.key.commit) < ($1.key.tap, $1.key.commit) }.map { key, group in
            "\(key.tap) @ \(key.commit.prefix(8))   ·   " + group.joined(separator: ", ")
        }
        return [("Installation", policies.joined(separator: " ")), ("Formula sources", sources.joined(separator: "\n"))]
    }

    func showFinalFiles(for review: BottleReview) {
        let removals = review.removedDestinations.count
        tabs.selectedSegment = removals == 0 && review.formulaReviews?.isEmpty == false ? 4 : 1
        changeSection()
        if removals > 0 { table.scrollRowToVisible(rows.count - removals) }
    }

    func showVerification() {
        tabs.selectedSegment = 2
        changeSection()
    }

    @objc private func changeSection() {
        table.deselectAll(nil)
        table.setAccessibilityLabel(["Installation packages", "Installation paths", "Installation verification", "Pinned formula source", "Staged formula files"][tabs.selectedSegment])
        // Adding columns can synchronously request cells for the old visible rows.
        table.delegate = nil
        for column in table.tableColumns { table.removeTableColumn(column) }
        if tabs.selectedSegment == 0 {
            table.headerView = header
            for column in packageColumns { table.addTableColumn(column) }
        } else {
            table.headerView = nil
            let column = NSTableColumn(identifier: .init("detail"))
            column.width = max(Self.width - 12, CGFloat(rows.map { $0.utf16.count }.max() ?? 0) * 8 + 24)
            table.addTableColumn(column)
        }
        table.delegate = self
        table.reloadData()
        table.scroll(.zero)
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

private final class CenteredLabelCell: NSTextFieldCell {
    override func drawingRect(forBounds bounds: NSRect) -> NSRect {
        var rect = super.drawingRect(forBounds: bounds)
        let height = min(rect.height, cellSize.height)
        rect.origin.y += (rect.height - height) / 2
        rect.size.height = height
        return rect
    }
}
