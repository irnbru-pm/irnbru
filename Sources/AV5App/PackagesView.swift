import AppKit
import AV5Core
import AV5Installation

@MainActor final class PackagesView: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let view = NSStackView()
    private struct Row {
        let name: String
        let version: String
        let source: String
        var updates: String
    }
    private struct Inventory: Decodable {
        struct Package: Decodable { let name: String; let version: String }
        let packages: [Package]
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
    let refreshItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesRefresh"))
    let upgradeItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesUpgrade"))
    let uninstallItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesUninstall"))
    private let uninstallButton = NSButton(title: "Uninstall", target: nil, action: nil)
    private let upgradeButton = NSButton(title: "Upgrade", target: nil, action: nil)
    private var upgrading = false
    var toolbarItems: [NSToolbarItem] { [refreshItem, upgradeItem, uninstallItem] }
    private var checked: [String: UpdateResult] = [:]
    private var updateFailure: String?
    private var checking = false
    private var checkRequest = UUID()
    private let table = NSTableView()
    private let status = NSTextField(wrappingLabelWithString: "Loading installed packages…")
    private let installer = NSButton(title: "Enable / Update Installer…", target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    private var rows: [Row] = []
    private var request = UUID()
    private var pending = 0
    private var failures: [String] = []

    init(peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void) {
        self.peer = peer; self.enableInstaller = enableInstaller
        super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 14
        refreshItem.label = "Refresh"; refreshItem.toolTip = "Refresh installed packages and check for updates"
        refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")
        refreshItem.target = self; refreshItem.action = #selector(checkForUpdates); refreshItem.autovalidates = false
        upgradeButton.target = self; upgradeButton.action = #selector(upgradeSelected)
        upgradeButton.bezelStyle = .texturedRounded; upgradeButton.isEnabled = false
        upgradeItem.label = "Upgrade Selected Package"; upgradeItem.view = upgradeButton; upgradeItem.autovalidates = false
        uninstallButton.target = self; uninstallButton.action = #selector(uninstallSelected)
        uninstallButton.bezelStyle = .texturedRounded; uninstallButton.isEnabled = false
        uninstallItem.label = "Uninstall Selected Package"; uninstallItem.view = uninstallButton; uninstallItem.autovalidates = false
        installer.target = self; installer.action = #selector(configureInstaller)
        installer.isHidden = true
        for (name, width) in [("Package", 150.0), ("Installed", 105.0), ("Source", 150.0), ("Updates", 290.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name; column.width = width; column.minWidth = 85
            table.addTableColumn(column)
        }
        table.style = .inset; table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .default; table.rowHeight = 34
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self; table.delegate = self
        table.setAccessibilityLabel("Installed packages")
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = true
        scroll.borderType = .bezelBorder; scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let note = NSTextField(wrappingLabelWithString: "Install packages with bru install <name>. Update checks do not install packages. Select a Homebrew package and choose Upgrade, or use bru upgrade <name>. Uninstall removes public links and retains protected files. Changes require review. GitHub CLI and AWS CLI update checks use this app’s reviewed catalog; manage their updates in the corresponding tool page.")
        note.textColor = .secondaryLabelColor
        for item in [installer, status, scroll, note] { view.addArrangedSubview(item) }
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(equalToConstant: 400).isActive = true
    }
    @objc private func configureInstaller() { enableInstaller() }
    func invalidate() {
        request = UUID(); checkRequest = UUID(); checking = false; upgrading = false; pending = 0; rows = []; checked = [:]; updateFailure = nil; table.reloadData(); updateUpgradeButton()
        refreshItem.isEnabled = false
        status.stringValue = "Reconnect to the helper to view installed packages."
    }
    @objc func refresh() {
        guard let peer = peer() else { invalidate(); return }
        guard !checking, !upgrading else { return }
        let id = UUID(); request = id; pending = 3; failures = []; rows = []
        table.reloadData(); updateUpgradeButton(); refreshItem.isEnabled = false; installer.isHidden = true
        status.stringValue = "Checking installed packages and reviewed updates…"
        peer.bottleInventory { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                if let data, data.count <= 2 * 1024 * 1024,
                   let inventory = try? JSONDecoder().decode(Inventory.self, from: data) {
                    self.rows += inventory.packages.map { Row(name: $0.name, version: $0.version, source: "Homebrew core", updates: self.cachedStatus(name: $0.name, version: $0.version) ?? (self.updateFailure == nil ? "Not checked" : "Check failed — try again")) }
                } else { self.failures.append(failure ?? "Package inventory unavailable.") }
                self.finishReply()
            }
        }
        for tool in ["gh", "aws"] {
            peer.toolUpdateState(tool) { [weak self] data, failure in
                Task { @MainActor in
                    guard let self, self.request == id else { return }
                    if let data, data.count <= 16384,
                       let snapshot = try? JSONDecoder().decode(UpdateSnapshot.self, from: data) {
                        let state = snapshot.installation
                        if let installed = state.installed {
                            let update = state.updateAvailable
                                ? (installed.version == state.candidate.version ? "Integration update available" : "\(state.candidate.version) available")
                                : "Up to date in reviewed catalog"
                            self.rows.append(Row(name: tool == "aws" ? "aws-cli" : "gh", version: installed.version,
                                                 source: tool == "aws" ? "AWS + IrnBru" : "Automic Vault Isotope", updates: update))
                        }
                    } else { self.failures.append(failure ?? "\(tool) update state unavailable.") }
                    self.finishReply()
                }
            }
        }
    }
    private func cachedStatus(name: String, version: String) -> String? {
        guard let result = checked[name], result.installed == version else { return nil }
        return result.text
    }
    @objc private func checkForUpdates() {
        guard !checking, !upgrading, pending == 0, let peer = peer() else { return }
        checking = true; updateUpgradeButton(); let id = UUID(); checkRequest = id
        refreshItem.isEnabled = false
        status.stringValue = "Checking Homebrew for updates…"
        peer.checkBottleUpdates { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.checkRequest == id else { return }
                self.checking = false
                guard let data, data.count <= 1024 * 1024,
                      let updates = try? JSONDecoder().decode(Updates.self, from: data) else {
                    self.checked = [:]
                    self.updateFailure = failure ?? "Could not check Homebrew. Try again."
                    self.refresh()
                    return
                }
                self.updateFailure = nil
                self.checked = updates.packages.reduce(into: [:]) { $0[$1.name] = $1 }
                self.refresh()
            }
        }
    }
    private func finishReply() {
        pending -= 1
        rows.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        table.reloadData(); updateUpgradeButton()
        guard pending == 0 else { return }
        refreshItem.isEnabled = true
        installer.isHidden = failures.isEmpty
        let messages = failures + [updateFailure].compactMap { $0 }
        status.stringValue = messages.isEmpty
            ? (rows.isEmpty ? "No packages installed." : "\(rows.count) installed packages")
            : "Some package information is unavailable. " + Array(Set(messages)).sorted().joined(separator: " ")
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateUpgradeButton() }
    private func updateUpgradeButton() {
        let selected = table.selectedRow
        uninstallButton.isEnabled = !upgrading && !checking && pending == 0 && rows.indices.contains(selected) && rows[selected].name != "bru"
        upgradeButton.isEnabled = !upgrading && !checking && pending == 0 && rows.indices.contains(selected) && rows[selected].source == "Homebrew core"
    }
    @objc private func uninstallSelected() {
        let selected = table.selectedRow
        guard !upgrading, !checking, pending == 0, rows.indices.contains(selected), let peer = peer() else { return }
        let name = rows[selected].name, id = request
        upgrading = true; updateUpgradeButton(); refreshItem.isEnabled = false
        status.stringValue = "Preparing \(name) for uninstall review…"
        peer.uninstallPackages(name) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.upgrading = false
                if result != nil { self.checked = [:]; self.refresh() }
                else {
                    self.status.stringValue = failure ?? "Uninstall failed."
                    self.refreshItem.isEnabled = true; self.updateUpgradeButton()
                }
            }
        }
    }
    @objc private func upgradeSelected() {
        let selected = table.selectedRow
        guard !upgrading, !checking, pending == 0, rows.indices.contains(selected),
              rows[selected].source == "Homebrew core", let peer = peer() else { return }
        let name = rows[selected].name, id = request
        upgrading = true; updateUpgradeButton()
        refreshItem.isEnabled = false
        status.stringValue = "Preparing \(name) and its dependencies for upgrade review…"
        peer.upgradeBottle(name) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.upgrading = false
                if result != nil {
                    self.checked = [:]; self.refresh()
                } else {
                    self.status.stringValue = failure ?? "Upgrade failed."
                    self.refreshItem.isEnabled = true
                    self.updateUpgradeButton()
                }
            }
        }
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let column = tableColumn else { return nil }
        let item = rows[row]
        let text: String
        switch column.identifier.rawValue {
        case "Package": text = item.name
        case "Installed": text = item.version
        case "Source": text = item.source
        default: text = item.updates
        }
        let cell = NSTextField(labelWithString: text)
        cell.lineBreakMode = .byTruncatingTail; cell.toolTip = column.identifier.rawValue == "Updates" ? checked[item.name]?.error ?? text : text
        if column.identifier.rawValue == "Package" { cell.font = .systemFont(ofSize: 13, weight: .medium) }
        return cell
    }
}
