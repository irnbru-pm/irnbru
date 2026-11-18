import AppKit
import IrnBruCore
import IrnBruInstallation
import ServiceManagement

@MainActor final class PackagesView: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let view = NSView()
    enum Upgrade: Sendable, Equatable {
        case bottle(String)
        case tool(String, candidate: String, replacing: String)
    }
    struct Row: Equatable {
        let name: String
        let version: String
        let source: String
        var updates: String
        var upgrade: Upgrade? = nil
    }
    private struct Inventory: Decodable {
        struct Package: Decodable { let name: String; let version: String }
        let packages: [Package]
        let dependencies: [String]?
        let explicit: [String]?
    }
    private struct UpdateResult: Decodable {
        let name: String; let installed: String; let latest: String?; let status: String; let error: String?
        var text: String {
            switch status {
            case "current": return "Up to date"
            case "available": return "\(latest ?? "New version") available"
            case "ahead": return "Newer than Homebrew (\(latest ?? "unknown"))"
            case "different": return "Homebrew version changed to \(latest ?? "unknown")"
            case "disabled": return "Disabled in Homebrew"
            default: return "Check failed — try again"
            }
        }
    }
    private struct Updates: Decodable { let packages: [UpdateResult] }
    let installerItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesInstaller"))
    private let installerSpacing = NSToolbarItem(itemIdentifier: .space)
    private var installerBusy = false
    private var installerMessage: String?
    let installItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesInstall"))
    let filterItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesFilter"))
    private let filterButton = NSButton(image: NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: "Hide Dependencies")!, target: nil, action: nil)
    private var dependencies = Set<String>()
    private var lastSnapshot: PackageSnapshot?
    var displayedRows: [Row] { filterButton.state == .on ? rows.filter { !dependencies.contains($0.name) || $0.upgrade != nil } : rows }
    let refreshItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesRefresh"))
    let upgradeItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesUpgrade"))
    private let upgradeButton = NSButton(title: "Upgrade", target: nil, action: nil)
    private var upgrading = false {
        didSet { if !upgrading { operationProgress = nil } }
    }
    private var operationProgress: String? {
        didSet { showToast(operationProgress, key: "progress") }
    }
    let summaryItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesSummary"))
    private let badges = NSStackView()
    var toolbarItems: [NSToolbarItem] { [summaryItem, installerItem, installerSpacing, filterItem, installItem, refreshItem, upgradeItem] }
    private var checked: [String: UpdateResult] = [:]
    private var checking = false
    private var snapshotTimer: Timer?
    let table = PackageTableView()
    private let toasts = NSStackView()
    private var toastValues: [String: String] = [:]
    private var toastCards: [String: NSView] = [:]
    var toastMessages: [String] { toastCards.keys.compactMap { toastValues[$0] } }
    var summaryLabels: [String] { badges.arrangedSubviews.compactMap { ($0 as? NSBox)?.contentView?.subviews.first as? NSTextField }.map(\.stringValue) }
    private let installer = NSButton(title: InstallerRegistration.currentActionTitle, target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    var rows: [Row] = []
    private var operationResult: String? {
        didSet { showToast(operationResult, key: "result") }
    }
    private let performUpgrade: (Upgrade, @escaping @Sendable (String?, String?) -> Void) -> Void
    private var request = UUID()
    private var pending = 0

    init(peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void, performUpgrade: ((Upgrade, @escaping @Sendable (String?, String?) -> Void) -> Void)? = nil) {
        self.peer = peer; self.enableInstaller = enableInstaller
        self.performUpgrade = performUpgrade ?? { target, reply in
            guard let service = peer() else { reply(nil, "Helper disconnected."); return }
            switch target {
            case .bottle(let name): service.upgradeBottle(name, reply: reply)
            case .tool(let name, let candidate, let replacing):
                service.publishTool(name, candidate: candidate, replacing: replacing, reply: reply)
            }
        }
        super.init()
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.view.window?.isVisible == true else { return }
                self.refresh()
            }
        }
        filterButton.setButtonType(.pushOnPushOff); filterButton.bezelStyle = .texturedRounded
        filterButton.state = .on; filterButton.target = self; filterButton.action = #selector(toggleDependencies)
        filterItem.label = "Hide Dependencies"; filterItem.toolTip = "Hide dependencies unless explicitly installed or an update is available"
        filterItem.view = filterButton; filterItem.autovalidates = false
        installItem.label = "Install Package"; installItem.toolTip = "Install a package"
        installItem.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Install Package")
        installItem.target = self; installItem.action = #selector(showInstall); installItem.autovalidates = false
        refreshItem.label = "Refresh"; refreshItem.toolTip = "Refresh installed packages and check for updates"
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
        refreshItem.target = self; refreshItem.action = #selector(checkForUpdates); refreshItem.autovalidates = false
        upgradeButton.target = self; upgradeButton.action = #selector(upgradeSelectedOrAll)
        upgradeButton.bezelStyle = .texturedRounded; upgradeButton.isEnabled = false
        upgradeItem.label = "Upgrade All Outdated Packages"; upgradeItem.toolTip = "Upgrade all packages with available updates"; upgradeItem.view = upgradeButton; upgradeItem.autovalidates = false
        installer.target = self; installer.action = #selector(configureInstaller)
        installer.bezelStyle = .texturedRounded
        installerItem.view = installer; installerItem.autovalidates = false
        updateInstallerItem(visible: false)
        for (name, width) in [("Package", 150.0), ("Installed", 105.0), ("Source", 150.0), ("Updates", 290.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name; column.width = width; column.minWidth = 85
            column.sortDescriptorPrototype = NSSortDescriptor(key: name, ascending: true)
            table.addTableColumn(column)
        }
        table.allowsMultipleSelection = true
        table.style = .inset; table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .default; table.rowHeight = 34
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.sortDescriptors = [NSSortDescriptor(key: "Package", ascending: true)]
        table.dataSource = self; table.delegate = self
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; table.menu = menu
        table.setAccessibilityLabel("Installed packages")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder; scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.borderType = .noBorder
        badges.spacing = 6
        summaryItem.view = badges; summaryItem.label = "Package summary"
        summaryItem.autovalidates = false
        toasts.orientation = .vertical; toasts.alignment = .trailing; toasts.spacing = 8
        for item in [scroll, toasts] {
            item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            toasts.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            toasts.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            toasts.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -32),
        ])
        showToast("Loading installed packages…", key: "status")
    }
    private func updateBadges(_ snapshot: PackageSnapshot?) {
        for badge in badges.arrangedSubviews { badge.removeFromSuperview() }
        guard let snapshot else { return }
        var labels = ["\(rows.count) installed"]
        let hidden = rows.count - displayedRows.count
        if hidden > 0 { labels.append("\(hidden) dependencies hidden") }
        if let checkedAt = snapshot.checkedAt {
            labels.append("Checked " + checkedAt.formatted(date: .omitted, time: .shortened))
        }
        for text in labels {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            let badge = NSBox()
            badge.boxType = .custom; badge.borderWidth = 0; badge.cornerRadius = 8
            badge.fillColor = .quaternaryLabelColor
            badge.contentViewMargins = .zero
            badge.contentView = NSView()
            badge.contentView!.translatesAutoresizingMaskIntoConstraints = false
            label.translatesAutoresizingMaskIntoConstraints = false
            badge.contentView!.addSubview(label)
            NSLayoutConstraint.activate([
                badge.contentView!.leadingAnchor.constraint(equalTo: badge.leadingAnchor, constant: 8),
                badge.contentView!.trailingAnchor.constraint(equalTo: badge.trailingAnchor, constant: -8),
                badge.contentView!.topAnchor.constraint(equalTo: badge.topAnchor, constant: 4),
                badge.contentView!.bottomAnchor.constraint(equalTo: badge.bottomAnchor, constant: -4),
                label.leadingAnchor.constraint(equalTo: badge.contentView!.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: badge.contentView!.trailingAnchor),
                label.topAnchor.constraint(equalTo: badge.contentView!.topAnchor),
                label.bottomAnchor.constraint(equalTo: badge.contentView!.bottomAnchor),
            ])
            badges.addArrangedSubview(badge)
        }
        badges.toolTip = snapshot.checkedAt.map { "Updates checked " + $0.formatted(date: .abbreviated, time: .shortened) }
    }
    private func showToast(_ message: String?, key: String) {
        // Polling must not bring back a dismissed message until its status changes.
        guard toastValues[key] != message else { return }
        toastValues[key] = message
        toastCards.removeValue(forKey: key)?.removeFromSuperview()
        guard let message else { return }
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss notification")!, target: self, action: #selector(dismissToast(_:)))
        close.identifier = NSUserInterfaceItemIdentifier(key)
        close.bezelStyle = .inline; close.isBordered = false
        close.setAccessibilityLabel("Dismiss: " + message)
        let content = NSStackView(views: [label, close])
        content.alignment = .top; content.spacing = 12
        content.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 12)
        let card = NSBox()
        card.boxType = .custom; card.borderWidth = 1; card.borderColor = .separatorColor
        card.cornerRadius = 10; card.fillColor = .controlBackgroundColor
        card.contentViewMargins = .zero; card.contentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            content.topAnchor.constraint(equalTo: card.topAnchor),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        toasts.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: toasts.widthAnchor).isActive = true
        let width = card.widthAnchor.constraint(equalToConstant: 360)
        width.priority = .defaultHigh; width.isActive = true
        toastCards[key] = card
    }
    @objc private func dismissToast(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        toastCards.removeValue(forKey: key)?.removeFromSuperview()
    }

    @objc func toggleDependencies() {
        table.deselectAll(nil); table.reloadData()
        if let lastSnapshot { apply(lastSnapshot) }
    }
    @objc private func showInstall() {
        guard canChangePackages, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Install Package"
        alert.informativeText = "Enter a Homebrew core package name."
        alert.addButton(withTitle: "Review Installation…")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Package name, e.g. node"
        field.setAccessibilityLabel("Package name")
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.installPackage(named: field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
    func installPackage(named name: String) {
        guard canChangePackages else { return }
        guard BottlePlan.validName(name) else { showToast("Enter a valid Homebrew core package name.", key: "status"); return }
        guard let peer = peer() else { invalidate(); return }
        let id = request
        upgrading = true; operationResult = nil; updateUpgradeButton(); refreshItem.isEnabled = false
        operationProgress = "Preparing \(name) for installation review…"
        let reply: @Sendable (String?, String?) -> Void = { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.upgrading = false
                self.operationResult = result ?? failure ?? "Installation failed."
                self.refresh()
            }
        }
        if name == "gh" { peer.installGH(reply: reply) }
        else { peer.installBottle(name, reply: reply) }

    }
    private func updateInstallerItem(visible: Bool) {
        installer.title = InstallerRegistration.currentActionTitle
        installerItem.label = installer.title; installerItem.toolTip = installer.title
        installerItem.isHidden = !visible; installerSpacing.isHidden = !visible
        installer.isEnabled = !installerBusy
    }
    func installerSetupStarted() {
        request = UUID(); pending = 0
        installerBusy = true
        installerMessage = InstallerRegistration.currentActionTitle.hasPrefix("Update") ? "Updating privileged helper…" : "Enabling privileged helper…"
        updateInstallerItem(visible: true); updateUpgradeButton(); refreshItem.isEnabled = false
        showToast(installerMessage, key: "installer")
        view.window?.displayIfNeeded()
    }
    func installerSetupFinished(message: String?) {
        installerBusy = false; installerMessage = message
        updateInstallerItem(visible: message != nil)
        showToast(message, key: "installer")
        if message != nil { updateUpgradeButton(); refreshItem.isEnabled = true }
        else { beginUpdateCheck() }
    }
    @objc private func configureInstaller() { enableInstaller() }
    func invalidate() {
        lastSnapshot = nil; dependencies = []; request = UUID(); checking = false; upgrading = false; pending = 0; rows = []; checked = [:]; table.reloadData(); updateUpgradeButton()
        refreshItem.isEnabled = false; installItem.isEnabled = false
        updateBadges(nil)
        showToast(nil, key: "refreshing")
        showToast("Reconnect to the helper to view installed packages.", key: "status")
    }
    @objc func refresh() { loadSnapshot(force: false) }
    @objc private func checkForUpdates() {
        guard canChangePackages else { return }
        operationResult = nil
        beginUpdateCheck()
    }
    private func beginUpdateCheck() { loadSnapshot(force: true) }
    private func loadSnapshot(force: Bool) {
        guard !upgrading, !installerBusy, pending == 0 else { return }
        guard let peer = peer() else { invalidate(); return }
        let id = request
        pending = 1
        peer.packageSnapshot(refresh: force) { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.pending = 0
                guard let data, data.count <= 6 * 1024 * 1024,
                      let snapshot = try? JSONDecoder().decode(PackageSnapshot.self, from: data) else {
                    self.showToast(failure ?? "Package information unavailable. Showing the last available results.", key: "status")
                    self.refreshItem.isEnabled = true
                    self.updateUpgradeButton()
                    return
                }
                self.apply(snapshot)
            }
        }
    }
    func apply(_ snapshot: PackageSnapshot) {
        lastSnapshot = snapshot
        checking = snapshot.refreshing
        if let data = snapshot.updates, let updates = try? JSONDecoder().decode(Updates.self, from: data) {
            checked = updates.packages.reduce(into: [:]) { $0[$1.name] = $1 }
        }
        let previousDisplay = displayedRows
        var next = rows
        if let data = snapshot.inventory, let inventory = try? JSONDecoder().decode(Inventory.self, from: data) {
            dependencies = inventory.explicit.map { Set(inventory.packages.map(\.name)).subtracting($0) } ?? Set(inventory.dependencies ?? [])
            next.removeAll { $0.source == "Homebrew core" }
            next += inventory.packages.map { package in
                let update = checked[package.name].flatMap { $0.installed == package.version ? $0 : nil }
                return Row(name: package.name, version: package.version, source: "Homebrew core",
                    updates: update?.text ?? "Not checked",
                    upgrade: update?.status == "available" ? .bottle(package.name) : nil)
            }
        }
        for tool in ["gh", "aws"] {
            guard let data = snapshot.tools[tool], let snapshot = try? JSONDecoder().decode(UpdateSnapshot.self, from: data) else { continue }
            let state = snapshot.installation
            let name = tool == "aws" ? "aws-cli" : "gh"
            next.removeAll { $0.name == name && $0.source != "Homebrew core" }
            if let installed = state.installed {
                let update = state.updateAvailable
                    ? (installed.version == state.candidate.version ? "Integration update available" : "\(state.candidate.version) available")
                    : "Up to date in reviewed catalog"
                next.append(Row(name: name, version: installed.version,
                    source: tool == "aws" ? "AWS + IrnBru" : "IrnBru Isotope", updates: update,
                    upgrade: state.updateAvailable ? .tool(tool, candidate: state.candidate.digest, replacing: installed.digest) : nil))
            }
        }
        next = sortedRows(next)
        if next != rows || previousDisplay != displayedRows {
            let selected = Set(table.selectedRowIndexes.compactMap { previousDisplay.indices.contains($0) ? previousDisplay[$0].name : nil })
            rows = next; table.reloadData()
            table.selectRowIndexes(IndexSet(displayedRows.indices.filter { selected.contains(displayedRows[$0].name) }), byExtendingSelection: false)
        }
        updateUpgradeButton(); refreshItem.isEnabled = !checking && !installerBusy && !upgrading
        updateInstallerItem(visible: installerBusy || snapshot.errors["inventory"] != nil)
        updateBadges(snapshot)
        showToast(nil, key: "status")
        showToast(checking ? "Refreshing…" : nil, key: "refreshing")
        showToast(snapshot.errors.isEmpty ? nil : "Showing last available results. " + snapshot.errors.values.sorted().joined(separator: " "), key: "snapshot")
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateUpgradeButton() }
    private var canChangePackages: Bool { !upgrading && !installerBusy && pending == 0 }
    private var upgradeSelection: [Row] {
        guard !table.selectedRowIndexes.isEmpty else { return rows }
        return table.selectedRowIndexes.compactMap { displayedRows.indices.contains($0) ? displayedRows[$0] : nil }
    }
    func updateUpgradeButton() {
        let count = upgradeSelection.filter { $0.upgrade != nil }.count
        upgradeItem.badge = count > 0 ? .count(count) : nil
        let scope = table.selectedRowIndexes.isEmpty ? "all" : "selected"
        let description = "Upgrade \(count) \(scope) outdated packages"
        upgradeItem.label = description; upgradeItem.toolTip = description
        upgradeButton.setAccessibilityLabel(description)
        upgradeButton.title = upgrading ? "Working…" : "Upgrade"
        installer.isEnabled = !installerBusy && !upgrading
        installItem.isEnabled = canChangePackages
        upgradeButton.isEnabled = canChangePackages && count > 0
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard displayedRows.indices.contains(table.selectedRow) else { return }
        let row = displayedRows[table.selectedRow]
        if dependencies.contains(row.name) {
            let item = menu.addItem(withTitle: "Keep Listed", action: #selector(keepListed(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = row.name; item.isEnabled = canChangePackages
            menu.addItem(.separator())
        }
        if row.upgrade != nil {
            let item = menu.addItem(withTitle: "Upgrade", action: #selector(upgradePackage(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = row.name; item.isEnabled = canChangePackages
            menu.addItem(.separator())
        }
        if row.name != "bru" {
            let item = menu.addItem(withTitle: "Uninstall…", action: #selector(uninstallPackage(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = row.name; item.isEnabled = canChangePackages
        }
    }
    @objc private func keepListed(_ item: NSMenuItem) {
        guard canChangePackages, let name = item.representedObject as? String, let peer = peer() else { return }
        let id = request
        upgrading = true; operationResult = nil; updateUpgradeButton()
        peer.keepPackageListed(name) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.upgrading = false
                self.operationResult = result ?? failure
                if result != nil, failure == nil {
                    self.dependencies.remove(name); self.table.reloadData()
                }
                self.beginUpdateCheck()
            }
        }
    }
    @objc private func uninstallPackage(_ item: NSMenuItem) {
        guard canChangePackages, let name = item.representedObject as? String,
              rows.contains(where: { $0.name == name }), let peer = peer() else { return }
        let id = request
        upgrading = true; operationResult = nil; updateUpgradeButton(); refreshItem.isEnabled = false
        operationProgress = "Preparing \(name) for uninstall review…"
        peer.uninstallPackages(name) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.upgrading = false
                self.operationResult = result ?? failure ?? "Uninstall failed."
                self.refresh()
            }
        }
    }
    @objc func upgradeSelectedOrAll() { upgradePackages(upgradeSelection) }
    @objc private func upgradePackage(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String, let row = rows.first(where: { $0.name == name }) else { return }
        upgradePackages([row])
    }
    private func upgradePackages(_ selection: [Row]) {
        let queue = selection.compactMap { row in row.upgrade.map { (row.name, $0) } }
        guard canChangePackages, !queue.isEmpty else { return }
        let id = request
        upgrading = true; operationResult = nil; updateUpgradeButton(); refreshItem.isEnabled = false
        operationProgress = "Preparing upgrade for \(queue[0].0) (1 of \(queue.count))…"
        Task { @MainActor in
            var completed = 0
            for (name, target) in queue {
                guard self.request == id else { return }
                self.operationProgress = "Preparing upgrade for \(name) (\(completed + 1) of \(queue.count))…"
                do {
                    let _: String = try await withCheckedThrowingContinuation { continuation in
                        self.performUpgrade(target) { result, failure in
                            if let result, failure == nil { continuation.resume(returning: result) }
                            else { continuation.resume(throwing: InstallError.message(failure ?? "Upgrade failed.")) }
                        }
                    }
                    completed += 1
                } catch {
                    guard self.request == id else { return }
                    if error.localizedDescription == InstallError.canceled.localizedDescription {
                        self.operationResult = completed == 0 ? "Upgrade canceled." : "Upgrade canceled. \(completed) upgrades completed."
                        break
                    }
                    self.operationResult = "Stopped at \(name): \(error.localizedDescription) \(completed) upgrades completed."
                    break
                }
            }
            guard self.request == id else { return }
            if self.operationResult == nil { self.operationResult = "\(completed) upgrades completed." }
            self.upgrading = false; self.checked = [:]; self.beginUpdateCheck()
        }
    }
    private func sortedRows(_ values: [Row]) -> [Row] {
        values.sorted { left, right in
            for descriptor in table.sortDescriptors {
                let lhs: String, rhs: String
                switch descriptor.key {
                case "Installed": lhs = left.version; rhs = right.version
                case "Source": lhs = left.source; rhs = right.source
                case "Updates": lhs = left.updates; rhs = right.updates
                default: lhs = left.name; rhs = right.name
                }
                let comparison = lhs.localizedStandardCompare(rhs)
                if comparison != .orderedSame {
                    return comparison == (descriptor.ascending ? .orderedAscending : .orderedDescending)
                }
            }
            return left.name.localizedStandardCompare(right.name) == .orderedAscending
        }
    }
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        let selected = Set(table.selectedRowIndexes.compactMap { displayedRows.indices.contains($0) ? displayedRows[$0].name : nil })
        rows = sortedRows(rows); table.reloadData()
        table.selectRowIndexes(IndexSet(displayedRows.indices.filter { selected.contains(displayedRows[$0].name) }), byExtendingSelection: false)
        updateUpgradeButton()
    }
    func numberOfRows(in tableView: NSTableView) -> Int { displayedRows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedRows.indices.contains(row), let column = tableColumn else { return nil }
        let item = displayedRows[row]
        let text: String
        switch column.identifier.rawValue {
        case "Package": text = item.name
        case "Installed": text = item.version
        case "Source": text = item.source
        default: text = item.updates
        }
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView ?? NSTableCellView()
        if cell.textField == nil {
            cell.identifier = column.identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.allowsExpansionToolTips = true
            cell.addSubview(label); cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        cell.textField?.stringValue = text
        cell.textField?.textColor = column.identifier.rawValue == "Updates" && text.hasPrefix("Up to date") ? .secondaryLabelColor : .labelColor
        cell.textField?.font = .systemFont(ofSize: 13, weight: column.identifier.rawValue == "Package" ? .medium : .regular)
        return cell
    }
}

// Context actions target the row under the pointer, not an unrelated selection.
@MainActor final class PackageTableView: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return super.menu(for: event)
    }
}
