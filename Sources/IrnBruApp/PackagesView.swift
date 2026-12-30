import AppKit
import IrnBruUI
import IrnBruCore
import IrnBruInstallation
import ServiceManagement
import SwiftUI

@MainActor final class PackagesView: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let view = NSView()
    typealias Upgrade = PackageUpgrade
    struct Row: Equatable {
        static let homebrewCoreSource = "Homebrew core"
        static let vendorSource = "Vendor"
        let name: String
        let version: String
        let source: String
        var updates: String
        var upgrade: Upgrade? = nil
        var majorUpgradeDeadline: Date? = nil
        var deferredUntil: Date? = nil
        var description: String = ""
        var updateVersion: String? = nil
        var size: Int64? = nil
        var totalSize: Int64? = nil
        var installedAt: Date? = nil
        var requestedBy: String = ""
        var installType: String = ""
        var license: String = ""
        var latestVersion: String = ""
        var installedDigest: String? = nil
        var isManagedTool = false
        var packagePrefix = ""
        var customization: String?
        var tapFormula: InstalledTapFormula?
        var tapHomepage: URL?
        var shortName: String?
        var formulaName: String { shortName ?? name }
        var packageName: String { packagePrefix + formulaName }

        var footnoteMarks: String {
            (customization == nil ? "" : "†") + (deferredUntil == nil ? "" : "‡")
        }

        var installReason: String? {
            switch installType {
            case "Explicit": return "Installed explicitly"
            case "Dependency":
                return requestedBy.isEmpty ? "Installed as a dependency" : "Installed as a dependency of \(requestedBy)"
            default: return nil
            }
        }
    }
    private struct Inventory: Decodable {
        struct Package: Decodable {
            let name: String; let version: String
            let source: String?; let size: String?; let installedAt: String?; let requestedBy: String?

            let goPackagePath: String?
            let tapRevision: String?
            let tapHomepage: String?
            let tapDescription: String?
            let customization: String?
            let distribution: String?

            var presentation: (source: String, prefix: String, shortName: String?) {
                switch source {
                case "cargo": return ("Cargo", "cargo/", String(name.dropFirst("cargo.".count)))
                case "go": return ("Go", "go/", goPackagePath)
                case "npm":
                    let package = try? NpmPackage.fromStoreName(name)
                    return ("npm registry", "npm/", package?.name)
                case "homebrew/core", nil:
                    return (distribution == "vendor" ? Row.vendorSource : Row.homebrewCoreSource, "", nil)
                case "homebrew/cask": return ("Homebrew cask", "", nil)
                case "rustup":
                    let channel = name.trimmingPrefix("rustup.")
                    return ("rustup", "rustup/", "rust@" + channel)
                case let tap?:
                    guard tap.contains("/") else {
                        return (tap, "", nil)
                    }
                    let formulaPrefix = "formula." + tap.replacingOccurrences(of: "/", with: ".") + "."
                    let shortName = name.hasPrefix(formulaPrefix) ? String(name.dropFirst(formulaPrefix.count)) : nil
                    return (tap, tap + "/", shortName)
                }
            }
        }
        let packages: [Package]
        let dependencies: [String]?
        let explicit: [String]?

        func totalSizes() -> [String: Int64] {
            var sizes: [String: Int64] = [:]
            var children: [String: [String]] = [:]
            for package in packages {
                sizes[package.name] = package.size.flatMap(Int64.init)
                for parent in (package.requestedBy ?? "").split(separator: ", ") {
                    children[String(parent), default: []].append(package.name)
                }
            }
            func total(for name: String) -> Int64? {
                var pending = [name]
                var counted = Set<String>()
                var sum: Int64 = 0
                while let next = pending.popLast() {
                    guard counted.insert(next).inserted else { continue }
                    guard let size = sizes[next], size >= 0, size <= Int64.max - sum else { return nil }
                    sum += size
                    pending.append(contentsOf: children[next] ?? [])
                }
                return sum
            }
            return packages.reduce(into: [:]) { $0[$1.name] = total(for: $1.name) }
        }
    }
    private struct UpdateResult: Decodable {
        let name: String; let installed: String; let latest: String?; let status: String; let error: String?
        let majorUpgradeDeadline: TimeInterval?
        let description: String?
        let license: String?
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
    private var installerBusy = false
    private var installerMessage: String?
    let installItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesInstall"))
    let filterItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesFilter"))
    private let filterButton = NSButton(image: NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: "Hide Dependencies")!, target: nil, action: nil)
    private var deferMajors = MajorUpgradePolicy.enabled
    private var hideDependencies: Bool
    private var dependencies = Set<String>()
    private var lastSnapshot: PackageSnapshot?
    private var hasCurrentInventory = false
    var displayedRows: [Row] { hideDependencies ? rows.filter { $0.deferredUntil == nil && (!dependencies.contains($0.name) || $0.upgrade != nil) } : rows }
    let refreshItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesRefresh"))
    let upgradeItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesUpgrade"))
    private let upgradeButton = NSButton(title: "Upgrade All", target: nil, action: nil)
    private var upgrading = false {
        didSet { if !upgrading { operationProgress = nil } }
    }
    private var operationProgress: String? {
        didSet { showToast(operationProgress, key: "progress") }
    }
    let summaryItem = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier("PackagesSummary"))
    private let badges = NSStackView()
    private lazy var infoItem: NSToolbarItemGroup = {
        let item = NSToolbarItemGroup(itemIdentifier: .init("PackagesInfo"),
            images: [NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Package Info")!],
            selectionMode: .selectAny, labels: ["Package Info"], target: self, action: #selector(toggleInfo))
        item.label = "Package Info"; item.toolTip = "Show or hide package info"
        item.autovalidates = false
        return item
    }()
    var toolbarItems: [NSToolbarItem] { [summaryItem, upgradeItem, filterItem, installItem, refreshItem, infoItem] }
    private lazy var inspector = NSHostingView(rootView: PackageInspector(row: nil))
    private var tableFullWidth: NSLayoutConstraint!
    private var inspectorLayout: [NSLayoutConstraint] = []
    private static let catalogDescriptions: [String: String] = {
        guard let catalog = try? PackageCatalog.local() else { return [:] }
        return catalog.packages.reduce(into: [:]) { $0[$1.name] = $1.desc }
    }()
    private var checked: [String: UpdateResult] = [:]
    private var checking = false
    private var snapshotTimer: Timer?
    let table = ContextMenuTableView()
    private let toasts = NSStackView()
    private var toastValues: [String: String] = [:]
    private var toastCards: [String: NSView] = [:]
    var toastMessages: [String] { toastCards.keys.compactMap { toastValues[$0] } }
    var summaryLabels: [String] { badges.arrangedSubviews.compactMap { $0 as? NSTextField }.map(\.stringValue) }
    let installer = NSButton(title: InstallerRegistration.currentActionTitle, target: nil, action: nil)
    private let peer: () -> EngineService?
    private let enableInstaller: () -> Void
    private static let sizeColumns = ["Size", "Size (MiB)", "Total Size"]
    private static let sizeUnitFont = NSFont.systemFont(ofSize: 13)
    private static let kilobyteRightMargin: CGFloat = {
        let attributes: [NSAttributedString.Key: Any] = [.font: sizeUnitFont]
        return (" MB" as NSString).size(withAttributes: attributes).width
             - (" kB" as NSString).size(withAttributes: attributes).width
    }()

    weak var navigationWindow: NSWindow?
    var installedPackagesChanged: ((Set<String>) -> Void)?
    var outdatedCountChanged: ((Int) -> Void)?
    var rows: [Row] = [] {
        didSet {
            outdatedCountChanged?(bulkUpgrades.count)
            installedPackagesChanged?(Set(rows.map(\.name)))
        }
    }
    private var operationResult: String? {
        didSet { showToast(operationResult, key: "result") }
    }
    private let performUpgrade: ([Upgrade], @escaping @Sendable (String?, String?) -> Void) -> Void
    private var request = UUID()
    private var pending = 0
    private(set) var refreshAfterInstallerChange = false

    init(peer: @escaping () -> EngineService?, enableInstaller: @escaping () -> Void, autosaveName: String? = "Packages", performUpgrade: (([Upgrade], @escaping @Sendable (String?, String?) -> Void) -> Void)? = nil) {
        self.peer = peer; self.enableInstaller = enableInstaller
        hideDependencies = autosaveName.flatMap { UserDefaults.standard.object(forKey: "\($0)HideDependencies") as? Bool } ?? true
        self.performUpgrade = performUpgrade ?? { target, reply in
            guard let service = peer() else { reply(nil, "Helper disconnected."); return }
            do { service.upgradePackages(try JSONEncoder().encode(target), reply: reply) }
            catch { reply(nil, error.localizedDescription) }
        }
        super.init()
        snapshotTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollSnapshot() }
        }
        filterButton.setButtonType(.pushOnPushOff); filterButton.bezelStyle = .texturedRounded
        filterButton.state = hideDependencies ? .on : .off
        filterButton.target = self; filterButton.action = #selector(toggleDependencies)
        filterItem.label = "Hide Dependencies"; filterItem.toolTip = "Hide deferred major upgrades and dependencies without available updates"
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
        installer.bezelStyle = .rounded
        // Use the old visibility preference as the starting layout for native autosave.
        let visible = UserDefaults.standard.stringArray(forKey: "PackageVisibleColumns") ?? ["Package", "Installed", "Size", "Description"]
        for (name, width) in [("Package", 200.0), ("Formula Name", 140.0), ("Installed", 125.0), ("Outdated", 120.0), ("Source", 110.0), ("Size", 85.0), ("Size (MiB)", 90.0), ("Total Size", 95.0), ("Installed on", 130.0), ("Requested by", 180.0), ("Install type", 140.0), ("License", 150.0), ("Latest version", 120.0), ("Status", 220.0), ("Description", 200.0)] {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name
            column.minWidth = name == "Size" ? 55 : 85
            column.width = width
            if Self.sizeColumns.contains(name) { column.headerCell.alignment = .right }
            column.sortDescriptorPrototype = NSSortDescriptor(key: name, ascending: true)
            column.isHidden = name != "Package" && !visible.contains(name)
            table.addTableColumn(column)
        }
        let headerMenu = NSMenu()
        headerMenu.delegate = self; headerMenu.autoenablesItems = false
        table.headerView?.menu = headerMenu
        table.allowsMultipleSelection = true
        table.style = .inset; table.usesAlternatingRowBackgroundColors = true
        table.rowSizeStyle = .default; table.rowHeight = 34
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.sortDescriptors = [NSSortDescriptor(key: "Package", ascending: true)]
        table.dataSource = self; table.delegate = self
        let menu = NSMenu(); menu.delegate = self; menu.autoenablesItems = false; table.menu = menu
        table.setAccessibilityLabel("Installed packages")
        let scroll = NSScrollView()
        scroll.contentView = PackagesClipView()
        scroll.hasVerticalScroller = true
        scroll.horizontalScrollElasticity = .none
        scroll.borderType = .bezelBorder; scroll.documentView = table
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.borderType = .noBorder
        badges.spacing = 12
        let title = NSTextField(labelWithString: "Packages")
        title.font = .systemFont(ofSize: 15, weight: .semibold)
        let heading = NSStackView(views: [title, badges])
        heading.spacing = 12; heading.alignment = .firstBaseline
        // Match the inset AppKit gives the other pages' native window titles.
        heading.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
        summaryItem.view = heading; summaryItem.label = "Package summary"
        summaryItem.isBordered = false; summaryItem.isNavigational = true
        summaryItem.autovalidates = false
        toasts.orientation = .vertical; toasts.alignment = .trailing; toasts.spacing = 8
        for item in [scroll, toasts] {
            item.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(item)
        }
        tableFullWidth = scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableFullWidth,
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            toasts.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -16),
            toasts.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            toasts.widthAnchor.constraint(lessThanOrEqualTo: scroll.widthAnchor, constant: -32),
        ])
        if let autosaveName {
            let showInfo = UserDefaults.standard.object(forKey: "\(autosaveName)ShowInfo") as? Bool ?? true
            infoItem.setSelected(showInfo, at: 0)
            if infoItem.isSelected(at: 0) { updateInspectorVisibility() }
            table.autosaveName = autosaveName
            table.autosaveTableColumns = true
        }
        showToast("Loading installed packages…", key: "status")
    }
    @objc private func toggleInfo() {
        if let autosaveName = table.autosaveName {
            UserDefaults.standard.set(infoItem.isSelected(at: 0), forKey: "\(autosaveName)ShowInfo")
        }
        updateInspectorVisibility()
    }

    private func updateInspectorVisibility() {
        if infoItem.isSelected(at: 0), let scroll = table.enclosingScrollView {
            inspector.sizingOptions = []
            inspector.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(inspector)
            let preferredWidth = inspector.widthAnchor.constraint(equalToConstant: 340)
            preferredWidth.priority = .defaultHigh
            inspectorLayout = [
                inspector.topAnchor.constraint(equalTo: view.topAnchor),
                inspector.bottomAnchor.constraint(equalTo: view.bottomAnchor),
                inspector.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                inspector.leadingAnchor.constraint(equalTo: scroll.trailingAnchor),
                inspector.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, multiplier: 0.55),
                preferredWidth,
            ]
            tableFullWidth.isActive = false
            NSLayoutConstraint.activate(inspectorLayout)
            updateInspector()
        } else {
            NSLayoutConstraint.deactivate(inspectorLayout)
            inspectorLayout = []
            inspector.removeFromSuperview()
            tableFullWidth.isActive = true
            inspector.rootView = PackageInspector(row: nil)
        }
        view.window?.recalculateKeyViewLoop()
    }

    private func updateInspector() {
        guard infoItem.isSelected(at: 0) else { return }
        let visible = displayedRows
        let row = table.selectedRowIndexes.count == 1 && visible.indices.contains(table.selectedRow)
            ? visible[table.selectedRow] : nil
        guard row != inspector.rootView.row else { return }
        inspector.rootView = PackageInspector(row: row)
    }
    private func updateBadges(_ snapshot: PackageSnapshot?) {
        for badge in badges.arrangedSubviews { badge.removeFromSuperview() }
        guard let snapshot else { return }
        var labels: [String] = []
        if !rows.isEmpty || (hasCurrentInventory && !snapshot.refreshing) { labels.append("\(rows.count) installed") }
        let hidden = rows.count - displayedRows.count
        if hidden > 0 { labels.append(hidden == 1 ? "1 package hidden" : "\(hidden) packages hidden") }
        if let checkedAt = snapshot.checkedAt {
            labels.append("Checked " + checkedAt.formatted(date: .omitted, time: .shortened))
        }
        if snapshot.errors["updates"] != nil { labels.append("Update check failed") }
        for text in labels {
            let label = NSTextField(labelWithString: text)
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.textColor = .secondaryLabelColor
            badges.addArrangedSubview(label)
        }
        badges.toolTip = snapshot.checkedAt.map { "Updates checked " + $0.formatted(date: .abbreviated, time: .shortened) }
    }
    private func showToast(_ message: String?, key: String, action: NSButton? = nil) {
        // Polling must not bring back a dismissed message until its status changes.
        guard toastValues[key] != message else { return }
        toastValues[key] = message
        toastCards.removeValue(forKey: key)?.removeFromSuperview()
        guard let message else { return }
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        let card = NSBox()
        card.boxType = .custom; card.borderWidth = 1; card.borderColor = .separatorColor
        card.cornerRadius = 10; card.fillColor = .controlBackgroundColor
        card.contentViewMargins = .zero
        card.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14),
            label.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
        ])
        if let action {
            card.addSubview(action)
            action.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                label.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
                action.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                action.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                action.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 8),
                action.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            ])
        } else {
            let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss notification")!, target: self, action: #selector(dismissToast(_:)))
            close.identifier = NSUserInterfaceItemIdentifier(key)
            close.isBordered = false
            close.setAccessibilityLabel("Dismiss: " + message)
            close.symbolConfiguration = .init(pointSize: 10, weight: .regular)
            card.addSubview(close)
            close.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                close.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
                close.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -2),
                close.topAnchor.constraint(equalTo: card.topAnchor, constant: 2),
                close.widthAnchor.constraint(equalToConstant: 22),
                close.heightAnchor.constraint(equalTo: close.widthAnchor),
                label.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            ])
        }
        toasts.addArrangedSubview(card)
        card.widthAnchor.constraint(lessThanOrEqualToConstant: 360).isActive = true
        toastCards[key] = card
    }
    @objc private func dismissToast(_ sender: NSButton) {
        guard let key = sender.identifier?.rawValue else { return }
        toastCards.removeValue(forKey: key)?.removeFromSuperview()
    }

    func majorUpgradePreferenceChanged(enabled: Bool) {
        deferMajors = enabled
        if let lastSnapshot { apply(lastSnapshot) }
    }

    @objc private func toggleDependencies() {
        let previousDisplay = displayedRows
        hideDependencies = filterButton.state == .on
        if let autosaveName = table.autosaveName {
            UserDefaults.standard.set(hideDependencies, forKey: "\(autosaveName)HideDependencies")
        }
        reloadTable(preservingSelectionIn: previousDisplay)
        if let lastSnapshot {
            updateUpgradeButton()
            updateBadges(lastSnapshot)
        }
    }
    @objc func showInstall() {
        guard canChangePackages, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Install Package"
        alert.informativeText = "Find a package, then review its installation."
        alert.addButton(withTitle: "Review Installation…")
        alert.addButton(withTitle: "Cancel")
        let installedSources = Dictionary(rows.map { ($0.name, $0.source) }, uniquingKeysWith: { first, _ in first })
        let picker = PackageSearchView(installedSources: installedSources)
        alert.accessoryView = picker
        alert.window.initialFirstResponder = picker.search
        alert.buttons[0].isEnabled = false
        picker.selectionChanged = { [weak alert] name in alert?.buttons.first?.isEnabled = name != nil }
        picker.load()
        alert.beginSheetModal(for: window) { [weak self] response in
            picker.cancel()
            guard response == .alertFirstButtonReturn, let name = picker.packageToInstall else { return }
            self?.installPackage(named: name)
        }
    }

    func installPackage(named name: String) {
        guard canChangePackages, !rows.contains(where: { $0.name == name }) else { return }
        reviewInstallation(named: name)
    }

    private func reviewInstallation(named name: String) {
        guard BottlePlan.validName(name) else { showToast("Enter a valid Homebrew package name.", key: "status"); return }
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
        peer.installBottleWithProgress(name, reply: reply)
    }
    func installerSetupStarted() {
        request = UUID(); pending = 0
        installerBusy = true
        hasCurrentInventory = false
        updateBadges(lastSnapshot)
        installerMessage = InstallerRegistration.currentActionTitle.hasPrefix("Repair") ? "Repairing privileged helper…" : "Enabling privileged helper…"
        showToast(nil, key: "snapshot"); updateUpgradeButton(); refreshItem.isEnabled = false
        showToast(installerMessage, key: "installer")
        view.window?.displayIfNeeded()
    }
    func installerSetupFinished(message: String?) {
        installerBusy = false; installerMessage = message
        installer.title = InstallerRegistration.currentActionTitle
        showToast(message, key: "installer", action: installer)
        if message != nil { updateUpgradeButton(); refreshItem.isEnabled = true }
        else { beginUpdateCheck() }
    }
    @objc private func configureInstaller() { enableInstaller() }
    private var helperStatus: String?

    func invalidate(message: String = "Open General to reconnect the menu helper.", action: NSButton? = nil) {
        helperStatus = message
        lastSnapshot = nil; dependencies = []; request = UUID(); checking = false; upgrading = false; pending = 0; rows = []; checked = [:]; table.reloadData(); updateUpgradeButton()
        hasCurrentInventory = false
        refreshItem.isEnabled = false; installItem.isEnabled = false
        updateBadges(nil)
        showToast(nil, key: "refreshing")
        showToast(message, key: "status", action: action)
    }
    func pollSnapshot() {
        guard checking || (navigationWindow ?? view.window)?.isVisible == true else { return }
        refresh()
    }
    @objc func refresh() { loadSnapshot(force: false) }
    func installerVerified(changed: Bool) {
        // Settings can approve the current generation while the cache still holds a connection failure.
        guard changed || installerMessage != nil || installer.isDescendant(of: view) else { return }
        installerMessage = nil
        showToast(nil, key: "installer")
        refreshAfterInstallerChange = true
        refresh()
    }
    @objc private func checkForUpdates() {
        guard canChangePackages else { return }
        operationResult = nil
        beginUpdateCheck()
    }
    private func beginUpdateCheck() { loadSnapshot(force: true) }
    private func loadSnapshot(force: Bool) {
        guard !upgrading, !installerBusy, pending == 0 else { return }
        guard let peer = peer() else {
            if helperStatus == nil { invalidate() }
            return
        }
        helperStatus = nil
        let id = request
        pending = 1
        let refresh = force || refreshAfterInstallerChange
        refreshAfterInstallerChange = false
        peer.packageSnapshot(refresh: refresh) { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.pending = 0
                guard let data, data.count <= 6 * 1024 * 1024,
                      let snapshot = try? JSONDecoder().decode(PackageSnapshot.self, from: data) else {
                    self.hasCurrentInventory = false
                    self.updateBadges(self.lastSnapshot)
                    self.showToast(failure ?? "Package information unavailable. Showing the last available results.", key: "status")
                    self.refreshItem.isEnabled = true
                    self.updateUpgradeButton()
                    return
                }
                self.apply(snapshot)
            }
        }
    }
    private func deadline(package: String, installed: String, candidate: String?, timestamp: TimeInterval?) -> Date? {
        if let timestamp { return Date(timeIntervalSince1970: timestamp) }
        guard let candidate, let major = MajorUpgradePolicy.initialMajor(installed: installed, candidate: candidate) else { return nil }
        return MajorUpgradePolicy.deadline(package: package, major: major, catalogDate: nil)
    }

    func apply(_ snapshot: PackageSnapshot, installerStatus: SMAppService.Status = SMAppService.daemon(plistName: "dev.mxcl.irnbru.bru-installer.plist").status) {
        helperStatus = nil
        lastSnapshot = snapshot
        checking = snapshot.refreshing
        if let data = snapshot.updates, let updates = try? JSONDecoder().decode(Updates.self, from: data) {
            checked = updates.packages.reduce(into: [:]) { $0[$1.name] = $1 }
        }
        let previousDisplay = displayedRows
        var next = rows
        let inventory = snapshot.inventory.flatMap { try? JSONDecoder().decode(Inventory.self, from: $0) }
        hasCurrentInventory = inventory != nil && installerStatus == .enabled && snapshot.errors["inventory"] == nil
            && snapshot.errors["gh"] == nil && snapshot.errors["aws"] == nil
        if let inventory {
            let dependencyNames = inventory.explicit.map { Set(inventory.packages.map(\.name)).subtracting($0) }
                ?? inventory.dependencies.map { Set($0) }
            dependencies = dependencyNames ?? []
            next.removeAll { !$0.isManagedTool }
            let totalSizes = inventory.totalSizes()
            next += inventory.packages.map { package in
                let update = checked[package.name].flatMap { $0.installed == package.version ? $0 : nil }
                let presentation = package.presentation
                var row = Row(name: package.name, version: package.version, source: presentation.source,
                    updates: update?.text ?? "Not checked",
                    upgrade: update?.status == "available" ? .bottle(package.name) : nil,
                    majorUpgradeDeadline: deadline(package: package.name, installed: package.version,
                        candidate: update?.status == "available" ? update?.latest : nil, timestamp: update?.majorUpgradeDeadline),
                    description: String((checked[package.name]?.description ?? Self.catalogDescriptions[package.name] ?? "").prefix(2048))
                        .components(separatedBy: .controlCharacters).joined(separator: " "),
                    updateVersion: update?.status == "available" ? update?.latest : nil,
                    size: package.size.flatMap(Int64.init), totalSize: totalSizes[package.name],
                    installedAt: package.installedAt.flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) },
                    requestedBy: package.requestedBy ?? "",
                    installType: dependencyNames.map { $0.contains(package.name) ? "Dependency" : "Explicit" } ?? "",
                    license: checked[package.name]?.license ?? "",
                    latestVersion: checked[package.name]?.latest ?? "",
                    packagePrefix: presentation.prefix, customization: package.customization, shortName: presentation.shortName)
                if presentation.source.contains("/"), let name = presentation.shortName {
                    row.tapFormula = InstalledTapFormula(tap: row.source, name: name, revision: package.tapRevision ?? "")
                    row.tapHomepage = PackageInspectorMetadata.webURL(package.tapHomepage)
                    if let summary = package.tapDescription { row.description = summary }
                }
                return row
            }
        }
        for package in ManagedPackage.allCases where package != .jq {
            let tool = package.rawValue
            guard let data = snapshot.tools[tool], let snapshot = try? JSONDecoder().decode(UpdateSnapshot.self, from: data) else { continue }
            let state = snapshot.installation
            let name = package.packageName
            next.removeAll { $0.name == name && $0.isManagedTool }
            if let installed = state.installed {
                let update = state.updateAvailable
                    ? (installed.displayVersion == state.candidate.displayVersion ? "Integration update available" : "\(state.candidate.displayVersion) available")
                    : (state.discoveryError ?? "Up to date in reviewed catalog")
                next.append(Row(name: name, version: installed.displayVersion,
                    source: package.source, updates: update,
                    upgrade: state.updateAvailable ? .tool(tool, candidate: state.candidate.digest, replacing: installed.digest) : nil,
                    majorUpgradeDeadline: deadline(package: tool, installed: installed.displayVersion,
                        candidate: state.updateAvailable ? state.candidate.displayVersion : nil, timestamp: snapshot.majorUpgradeDeadline),
                    description: tool == "hog" ? "PostHog CLI with protected login." : tool == "az" ? "Azure CLI with protected user login." : tool == "doctl" ? "DigitalOcean CLI with protected contexts." : tool == "fly" ? "Fly.io app status with protected tokens." : tool == "cf" ? "Cloudflare CLI with protected OAuth profiles." : tool == "gcloud" ? "Google Cloud CLI with protected user OAuth." : tool == "aws" ? "Manage AWS services from the command line." : tool == "gh" ? "GitHub’s command-line tool." : "\(tool.capitalized) CLI with protected login.",
                    updateVersion: state.updateAvailable ? state.candidate.displayVersion : nil,
                    size: Int64(installed.size), totalSize: Int64(installed.size), installedAt: state.installedAt,
                    installType: "Explicit", license: tool == "cf" ? "MIT OR Apache-2.0" : ["gh", "firebase", "hog", "supabase", "railway", "keyring"].contains(tool) ? "MIT" : "Apache-2.0",
                    latestVersion: state.candidate.displayVersion, installedDigest: installed.digest, isManagedTool: true,
                    customization: "IrnBru integrates \(package.name) with its credential controls."))
            }
        }
        let now = Date.now
        for index in next.indices {
            next[index].deferredUntil = next[index].majorUpgradeDeadline.flatMap { deferMajors && $0 > now ? $0 : nil }
        }
        next = sortedRows(next)
        if next != rows || previousDisplay != displayedRows {
            rows = next
            reloadTable(preservingSelectionIn: previousDisplay)
        }
        updateUpgradeButton(); refreshItem.isEnabled = !checking && !installerBusy && !upgrading
        updateBadges(snapshot)
        showToast(nil, key: "status")
        showToast(checking ? "Refreshing…" : nil, key: "refreshing")
        guard !installerBusy else { return }
        let helperRequired = snapshot.errors.values.contains { error in
            error.hasPrefix("Installer disconnected") || error.hasPrefix("Cannot connect to the IrnBru installer")
                || error.hasPrefix("Installer unavailable") || error.hasPrefix("Installer catalog differs")
                || error.hasPrefix("Open Packages in IrnBru") || error.hasPrefix("Installer did not respond")
        } || (installerStatus != .enabled && snapshot.errors["inventory"] != nil)
        if helperRequired {
            installer.title = InstallerRegistration.actionTitle(status: installerStatus)
            let message = installerStatus == .enabled ? "The privileged helper needs an update." : "Enable the privileged helper to manage packages."
            showToast(installerMessage ?? message, key: "installer", action: installer)
            showToast(nil, key: "snapshot")
        } else {
            if snapshot.inventory != nil && snapshot.errors["inventory"] == nil { installerMessage = nil }
            showToast(installerMessage, key: "installer", action: installer)
            showToast(snapshot.errors.isEmpty ? nil : "Showing last available results. " + snapshot.errors.values.sorted().joined(separator: " "), key: "snapshot")
        }
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateUpgradeButton() }
    var canChangePackages: Bool { !upgrading && !installerBusy && pending == 0 }
    private var bulkUpgrades: [Row] { rows.filter { $0.upgrade != nil && $0.deferredUntil == nil } }
    var canUpgradeOutdatedPackages: Bool { canChangePackages && !bulkUpgrades.isEmpty }
    private var upgradeSelection: [Row] {
        guard !table.selectedRowIndexes.isEmpty else { return bulkUpgrades }
        return table.selectedRowIndexes.compactMap { displayedRows.indices.contains($0) ? displayedRows[$0] : nil }
    }
    func updateUpgradeButton() {
        updateInspector()
        let count = upgradeSelection.filter { $0.upgrade != nil }.count
        upgradeButton.image = CountBadge.image(count: count, kind: .outdated, leftPadding: 5)
        upgradeButton.imagePosition = count > 0 ? .imageTrailing : .noImage
        let scope = table.selectedRowIndexes.isEmpty ? "All" : "Selected"
        let description = "Upgrade \(count) \(scope.lowercased()) outdated packages"
        upgradeItem.label = description; upgradeItem.toolTip = description
        upgradeButton.setAccessibilityLabel(description)
        upgradeButton.title = upgrading ? "Working…" : "Upgrade \(scope)"
        installer.isEnabled = !installerBusy && !upgrading
        installItem.isEnabled = canChangePackages
        upgradeButton.isEnabled = canChangePackages && count > 0
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        if menu === table.headerView?.menu {
            for column in table.tableColumns {
                let item = menu.addItem(withTitle: column.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
                item.target = self; item.representedObject = column
                item.state = column.isHidden ? .off : .on
                item.isEnabled = column.identifier.rawValue != "Package"
            }
            return
        }
        guard displayedRows.indices.contains(table.selectedRow) else { return }
        let row = displayedRows[table.selectedRow]
        if dependencies.contains(row.name) {
            let item = menu.addItem(withTitle: BottlePlan.managesVariantCommands(row.name) ? "Keep Listed…" : "Keep Listed", action: #selector(keepListed(_:)), keyEquivalent: "")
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
    @objc func toggleColumn(_ sender: NSMenuItem) {
        guard let column = sender.representedObject as? NSTableColumn, column.identifier.rawValue != "Package" else { return }
        column.isHidden.toggle()
    }
    @objc private func keepListed(_ item: NSMenuItem) {
        guard canChangePackages, let name = item.representedObject as? String, let peer = peer() else { return }
        if BottlePlan.managesVariantCommands(name) {
            reviewInstallation(named: name)
            return
        }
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
    func upgradeOutdatedPackages() { upgradePackages(bulkUpgrades) }
    @objc private func upgradePackage(_ item: NSMenuItem) {
        guard let name = item.representedObject as? String, let row = rows.first(where: { $0.name == name }) else { return }
        upgradePackages([row])
    }
    private func upgradePackages(_ selection: [Row]) {
        let targets = selection.compactMap(\.upgrade)
        guard canChangePackages, !targets.isEmpty else { return }
        let id = request
        upgrading = true; operationResult = nil; updateUpgradeButton(); refreshItem.isEnabled = false
        operationProgress = "Preparing package upgrades…"
        performUpgrade(targets) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.operationResult = failure ?? result ?? "Upgrade failed."
                self.upgrading = false; self.checked = [:]; self.beginUpdateCheck()
            }
        }
    }
    private func sortedRows(_ values: [Row]) -> [Row] {
        values.sorted { left, right in
            for descriptor in table.sortDescriptors {
                if let key = descriptor.key, Self.sizeColumns.contains(key) {
                    let lhs = (key == "Total Size" ? left.totalSize : left.size) ?? -1
                    let rhs = (key == "Total Size" ? right.totalSize : right.size) ?? -1
                    if lhs != rhs { return descriptor.ascending ? lhs < rhs : lhs > rhs }
                    continue
                }
                if descriptor.key == "Installed on" {
                    let lhs = left.installedAt?.timeIntervalSince1970
                    let rhs = right.installedAt?.timeIntervalSince1970
                    if lhs != rhs { return descriptor.ascending ? (lhs ?? -.infinity) < (rhs ?? -.infinity) : (lhs ?? -.infinity) > (rhs ?? -.infinity) }
                    continue
                }
                let lhs: String, rhs: String
                switch descriptor.key {
                case "Installed": lhs = left.version; rhs = right.version
                case "Outdated": lhs = left.updateVersion ?? ""; rhs = right.updateVersion ?? ""
                case "Source": lhs = left.source; rhs = right.source
                case "Description": lhs = left.description; rhs = right.description
                case "Requested by": lhs = left.requestedBy; rhs = right.requestedBy
                case "Install type": lhs = left.installType; rhs = right.installType
                case "License": lhs = left.license; rhs = right.license
                case "Latest version": lhs = left.latestVersion; rhs = right.latestVersion
                case "Status": lhs = left.updates; rhs = right.updates
                default: lhs = left.formulaName; rhs = right.formulaName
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
        let previousDisplay = displayedRows
        rows = sortedRows(rows)
        reloadTable(preservingSelectionIn: previousDisplay)
        updateUpgradeButton()
    }
    private func reloadTable(preservingSelectionIn previousDisplay: [Row]) {
        struct RowID: Hashable {
            let name: String
            let source: String
        }
        let selected = Set(table.selectedRowIndexes.compactMap { index -> RowID? in
            guard previousDisplay.indices.contains(index) else { return nil }
            let row = previousDisplay[index]
            return RowID(name: row.name, source: row.source)
        })
        table.reloadData()
        let visible = displayedRows
        let indexes = visible.indices.filter { selected.contains(RowID(name: visible[$0].name, source: visible[$0].source)) }
        table.selectRowIndexes(IndexSet(indexes), byExtendingSelection: false)
    }
    func numberOfRows(in tableView: NSTableView) -> Int { displayedRows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayedRows.indices.contains(row), let column = tableColumn else { return nil }
        let item = displayedRows[row]
        let text: String
        var sizeUnit: String?
        switch column.identifier.rawValue {
        case "Package": text = item.packageName
        case "Formula Name": text = item.formulaName
        case "Installed": text = item.version
        case "Outdated": text = item.updateVersion ?? ""
        case "Source": text = item.source
        case "Description": text = item.description
        case "Size", "Total Size":
            guard let bytes = column.identifier.rawValue == "Total Size" ? item.totalSize : item.size else { text = "—"; break }
            let inKilobytes = bytes < 1_000_000
            let amount = Double(bytes) / (inKilobytes ? 1_000 : 1_000_000)
            let decimals = !inKilobytes && bytes < 10_000_000 ? 1 : 0
            text = amount.formatted(.number.precision(.fractionLength(decimals)))
            sizeUnit = inKilobytes ? "kB" : "MB"
        case "Size (MiB)":
            text = item.size.map { (Double($0) / 1_048_576).formatted(.number.precision(.fractionLength(1))) } ?? "—"
        case "Installed on": text = item.installedAt?.formatted(date: .abbreviated, time: .omitted) ?? "—"
        case "Requested by": text = item.requestedBy.isEmpty ? "—" : item.requestedBy
        case "Install type": text = item.installType.isEmpty ? "—" : item.installType
        case "License": text = item.license.isEmpty ? "—" : item.license
        case "Latest version": text = item.latestVersion.isEmpty ? "—" : item.latestVersion
        case "Status": text = item.updates
        default: text = ""
        }
        let isVersion = ["Installed", "Outdated", "Latest version"].contains(column.identifier.rawValue)
        let cell = tableView.makeView(withIdentifier: column.identifier, owner: self) as? NSTableCellView
            ?? (isVersion ? VersionCell() : NSTableCellView())
        if cell.textField == nil {
            cell.identifier = column.identifier
            let label = NSTextField(labelWithString: "")
            label.translatesAutoresizingMaskIntoConstraints = false
            label.lineBreakMode = .byTruncatingTail
            label.maximumNumberOfLines = 1
            label.allowsExpansionToolTips = true
            cell.addSubview(label); cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                label.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let paragraph = NSMutableParagraphStyle()
        let isSize = Self.sizeColumns.contains(column.identifier.rawValue)
        if isSize { paragraph.alignment = .right }
        if sizeUnit == "kB" { paragraph.tailIndent = -Self.kilobyteRightMargin }
        paragraph.lineBreakMode = .byTruncatingTail
        let value = NSMutableAttributedString(string: text, attributes: [
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraph,
        ])
        if column.identifier.rawValue == "Package", !item.footnoteMarks.isEmpty {
            value.append(NSAttributedString(string: item.footnoteMarks, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        func colorRevisionSuffix(of version: String, color: NSColor = .tertiaryLabelColor) {
            guard let suffix = version.range(of: #"(_|\+bru\.)[0-9]+$"#, options: .regularExpression) else { return }
            let length = version[suffix].utf16.count
            value.addAttribute(.foregroundColor, value: color,
                               range: NSRange(location: value.length - length, length: length))
        }
        if isVersion {
            colorRevisionSuffix(of: text)
        }
        if column.identifier.rawValue == "Installed", let version = item.updateVersion {
            value.append(NSAttributedString(string: " → ", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
            value.append(NSAttributedString(string: version, attributes: [.foregroundColor: NSColor.irnBruOrangeInk]))
            colorRevisionSuffix(of: version, color: VersionCell.upgradeRevisionColor)
        }
        let font = isSize
            ? NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
            : NSFont.systemFont(ofSize: 13)
        value.addAttribute(.font, value: font, range: NSRange(location: 0, length: value.length))
        if column.identifier.rawValue == "Package", !item.packagePrefix.isEmpty {
            value.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                               range: NSRange(location: 0, length: item.packagePrefix.utf16.count))
        }
        if let sizeUnit {
            value.append(NSAttributedString(string: " " + sizeUnit, attributes: [
                .font: Self.sizeUnitFont,
                .foregroundColor: NSColor.secondaryLabelColor,
                .paragraphStyle: paragraph,
            ]))
        }
        if let versionCell = cell as? VersionCell {
            versionCell.version = value
        } else {
            cell.textField?.attributedStringValue = value
        }
        return cell
    }
}

private final class VersionCell: NSTableCellView {
    static let upgradeRevisionColor = NSColor(name: nil) { appearance in
        var color = NSColor.tertiaryLabelColor
        appearance.performAsCurrentDrawingAppearance {
            // Blending with opaque orange doubles the alpha. Compensate only for the tint’s contrast loss.
            let adjustment = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 1.16 : 1.14
            let alpha = min(1, color.alphaComponent * adjustment)
            color = color.blended(withFraction: 0.35, of: .irnBruOrangeInk)?.withAlphaComponent(alpha) ?? color
        }
        return color
    }

    var version = NSAttributedString() {
        didSet { updateText() }
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { updateText() }
    }

    private func updateText() {
        guard backgroundStyle == .emphasized else {
            textField?.attributedStringValue = version
            return
        }
        let selected = NSMutableAttributedString(attributedString: version)
        let range = NSRange(location: 0, length: version.length)
        // A custom foreground color prevents AppKit from adapting the label colors for selection.
        version.enumerateAttribute(.foregroundColor, in: range) { color, run, _ in
            if color as? NSColor == .irnBruOrangeInk {
                selected.addAttribute(.foregroundColor, value: NSColor.labelColor, range: run)
            } else if color as? NSColor == Self.upgradeRevisionColor {
                selected.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: run)
            }
        }
        textField?.attributedStringValue = selected
    }
}

private final class PackagesClipView: NSClipView {
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard bounds.width > 0, let table = documentView as? NSTableView,
              table.frame.width > bounds.width else { return }
        // AppKit can keep the initial column widths even after the clip view is narrower.
        table.sizeLastColumnToFit()
    }

    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: NSPoint(x: 0, y: newOrigin.y))
    }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var bounds = super.constrainBoundsRect(proposedBounds)
        bounds.origin.x = 0
        return bounds
    }
}

// Context actions target the row under the pointer, not an unrelated selection.
@MainActor final class ContextMenuTableView: NSTableView {
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        return super.menu(for: event)
    }
}
