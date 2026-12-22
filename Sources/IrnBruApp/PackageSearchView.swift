import AppKit
import IrnBruCore
import IrnBruInstallation
import IrnBruUI

@MainActor final class PackageSearchView: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let search = NSSearchField()
    let table: NSTableView = PackageResultsTable()
    private let status = NSTextField(labelWithString: "Loading package catalog…")
    private var packages: [String: PackageCatalog.Package] = [:]
    private let installedSources: [String: String]
    private var catalogStatus: String? = "Loading package catalog…"
    private(set) var results: [String] = []
    private var task: Task<Void, Never>?
    private var discoveryTask: Task<Void, Never>?
    private var suggestions: [String] = []
    private var queryIsEmpty: Bool { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var selectionChanged: (String?) -> Void = { _ in }
    var selectedPackage: String? {
        table.selectedRow >= 0 && results.indices.contains(table.selectedRow) ? results[table.selectedRow] : nil
    }

    var packageToInstall: String? {
        guard let name = selectedPackage, installedSources[name] == nil else { return nil }
        return name
    }

    init(installedSources: [String: String] = [:]) {
        self.installedSources = Dictionary(installedSources.map { (Self.installRowName($0.key), $0.value) },
                                           uniquingKeysWith: { first, _ in first })
        super.init(frame: NSRect(x: 0, y: 0, width: 520, height: 430))
        search.frame = NSRect(x: 0, y: 400, width: 520, height: 28)
        search.autoresizingMask = [.width]
        search.placeholderString = "Search packages, e.g. node"
        search.setAccessibilityLabel("Search packages")
        search.delegate = self
        search.sendsSearchStringImmediately = true
        addSubview(search)
        status.frame = NSRect(x: 0, y: 372, width: 520, height: 20)
        status.autoresizingMask = [.width]
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        addSubview(status)
        let scroll = PackageResultsScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 360))
        scroll.autoresizingMask = [.width]
        scroll.hasVerticalScroller = true; scroll.borderType = .bezelBorder
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("package"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil; table.rowHeight = PackageSearchCell.height
        table.intercellSpacing = NSSize(width: 0, height: 12)
        table.gridStyleMask = .solidHorizontalGridLineMask
        table.gridColor = .separatorColor
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.delegate = self; table.dataSource = self
        table.setAccessibilityLabel("Matching packages")
        scroll.documentView = table
        table.sizeLastColumnToFit()
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { task?.cancel(); discoveryTask?.cancel() }

    func load() {
        cancel()
        let cached = PackageDiscovery.local()
        suggestions = cached?.names ?? []
        if cached?.needsRefresh != false {
            discoveryTask = Task { [weak self] in
                guard let names = try? await PackageDiscovery.update(), !Task.isCancelled else { return }
                self?.show(suggestions: names)
            }
        }
        do {
            let local = try PackageCatalog.local()
            show(packages: local.packages)
            guard local.needsRefresh else { return }
        } catch {
            catalogStatus = "Loading package catalog…"
            updateResults()
        }
        task = Task { [weak self] in
            do {
                let packages = try await PackageCatalog.update()
                guard !Task.isCancelled, let self else { return }
                self.show(packages: packages)
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.catalogStatus = self.packages.isEmpty
                    ? "Catalog unavailable. Close and reopen to retry."
                    : "Using saved catalog. Couldn’t refresh from Homebrew."
                self.status.stringValue = self.catalogStatus ?? ""
            }
        }
    }
    func cancel() { task?.cancel(); discoveryTask?.cancel() }

    func show(packages: [PackageCatalog.Package]) {
        self.packages = Dictionary(packages.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.packages["azure-cli"] = .init(name: "azure-cli", desc: "Managed Azure public-cloud user session.", homepage: "https://learn.microsoft.com/cli/azure/", executables: ["az"])
        self.packages["doctl"] = .init(name: "doctl", desc: "Managed DigitalOcean context.", homepage: "https://docs.digitalocean.com/reference/doctl/", executables: ["doctl"])
        self.packages["vercel"] = .init(name: "vercel", desc: "Vercel CLI with protected login.", homepage: "https://vercel.com/docs/cli", executables: ["vercel", "vc"])
        self.packages["firebase-cli"] = .init(name: "firebase-cli", desc: "Firebase CLI with protected login.", homepage: "https://firebase.google.com/docs/cli", executables: ["firebase"])
        self.packages["hog"] = .init(name: "hog", desc: "PostHog CLI with protected login.", homepage: "https://posthog.com/docs/cli", executables: ["hog"])
        self.packages["supabase"] = .init(name: "supabase", desc: "Supabase CLI with protected login.", homepage: "https://supabase.com/docs/reference/cli", executables: ["supabase"])
        self.packages["keyring"] = .init(name: "keyring", desc: "Store and retrieve secrets by service and account.", homepage: "https://keyring.readthedocs.io", executables: ["keyring"])
        self.packages["railway"] = .init(name: "railway", desc: "Railway CLI with protected login.", homepage: "https://docs.railway.com/cli", executables: ["railway"])
        self.packages["flyctl"] = .init(name: "flyctl", desc: "Fly.io CLI with protected login and execution control.", homepage: "https://fly.io/docs/flyctl/", executables: ["fly", "flyctl"])
        self.packages["cloudflare-cli"] = .init(name: "cloudflare-cli", desc: "Cloudflare CLI with protected OAuth profiles.",
            homepage: "https://developers.cloudflare.com/cf/", executables: ["cf", "cloudflare"])
        self.packages["gcloud-cli"] = .init(name: "gcloud-cli", desc: "Google Cloud CLI with protected user OAuth.",
            homepage: "https://cloud.google.com/sdk/gcloud", executables: ["gcloud"])
        catalogStatus = nil
        refreshKeepingSelection()
    }

    func show(suggestions: [String]) {
        self.suggestions = suggestions
        if queryIsEmpty { refreshKeepingSelection() }
    }

    private func refreshKeepingSelection() {
        let selected = selectedPackage
        updateResults()
        if let selected, let index = results.firstIndex(of: selected) {
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
    }

    static func matches(_ packages: [PackageCatalog.Package], query: String) -> [String] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return [] }
        return packages.compactMap { package -> (name: String, rank: Int)? in
            let name = package.name.lowercased()
            let executables = (package.executables ?? []).map { $0.lowercased() }
            if name == query || package.matchingAlias(query) != nil { return (package.name, 0) }
            if name.hasPrefix(query + "@") { return (package.name, 1) }
            if executables.contains(query) { return (package.name, 2) }
            if name.hasPrefix(query) || executables.contains(where: { $0.hasPrefix(query) }) {
                return (package.name, 3)
            }
            if name.contains(query) || executables.contains(where: { $0.contains(query) }) {
                return (package.name, 4)
            }
            return nil
        }.sorted {
            guard $0.rank == $1.rank else { return $0.rank < $1.rank }
            if $0.rank == 1 { return $0.name.compare($1.name, options: .numeric) == .orderedDescending }
            return $0.name < $1.name
        }.map(\.name)
    }

    private static func installRowName(_ name: String) -> String {
        guard let package = ManagedPackage(installName: name) else { return name }
        return package.packageName
    }

    func controlTextDidChange(_ notification: Notification) { updateResults() }
    private func updateResults() {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var names = queryIsEmpty ? suggestions : Self.matches(Array(packages.values), query: query)
        if ManagedPackage(installName: query) != nil { names.insert(query, at: 0) }
        var seen = Set<String>()
        results = names.map(Self.installRowName).filter { packages[$0] != nil && seen.insert($0).inserted }
        table.deselectAll(nil); table.reloadData()
        selectionChanged(nil)
        if let catalogStatus {
            status.stringValue = catalogStatus
        } else if queryIsEmpty {
            status.stringValue = results.isEmpty ? "Type a package name to search Homebrew." : "New & trending on pkg.so"
        } else {
            status.stringValue = results.isEmpty ? "No matching packages." : (results.count == 1 ? "1 matching package" : "\(results.count) matching packages")
        }
    }
    private func catalogSource(_ name: String) -> String {
        if packages[name]?.isCask == true { return "Homebrew cask" }
        switch name {
        case "mise", "uv": return PackagesView.Row.vendorSource
        default: return PackagesView.Row.homebrewCoreSource
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { results.count }
    func tableViewSelectionDidChange(_ notification: Notification) { selectionChanged(packageToInstall) }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("result")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? PackageSearchCell ?? PackageSearchCell()
        cell.identifier = identifier
        let name = results[row]
        let source = installedSources[name] ?? ManagedPackage(installName: name)?.source ?? catalogSource(name)
        let suffix = packages[name]?.displayVersionSuffix
        let displayName = suffix.map { name.hasSuffix($0) ? name : name + $0 } ?? name
        let title = NSMutableAttributedString(string: displayName, attributes: [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)])
        if let suffix {
            title.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                               range: NSRange(location: title.length - suffix.utf16.count, length: suffix.utf16.count))
        }
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let alias = packages[name]?.matchingAlias(query)
        let detail = ((alias == displayName ? nil : alias).map { "  alias " + $0 + " · " } ?? "  ") + source + (installedSources[name] != nil ? " · Installed" : "")
        title.append(NSAttributedString(string: detail, attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.secondaryLabelColor
        ]))
        cell.title.attributedStringValue = title
        if let package = packages[name] {
            cell.information.show(description: package.desc, homepage: package.homepage)
        }
        return cell
    }
}

@MainActor private final class PackageSearchCell: NSTableCellView {
    static let height: CGFloat = 52
    let title = NSTextField(labelWithString: "")
    let information = PackageInformationView(frame: NSRect(x: 0, y: 0, width: 490, height: height), compact: true)
    override init(frame: NSRect) {
        super.init(frame: NSRect(x: 0, y: 0, width: 490, height: Self.height))
        title.frame = NSRect(x: 8, y: 25, width: 446, height: 20)
        title.lineBreakMode = .byTruncatingTail
        title.autoresizingMask = [.width]
        information.autoresizingMask = [.width]
        addSubview(information); addSubview(title)
        textField = title
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor private final class PackageResultsTable: NSTableView {
    private var focusClick: NSEvent?

    var isTakingFocusFromClick: Bool {
        guard let focusClick else { return false }
        return NSApp.currentEvent === focusClick
    }

    override func becomeFirstResponder() -> Bool {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown,
           visibleRect.contains(convert(event.locationInWindow, from: nil)) {
            focusClick = event
        }
        return super.becomeFirstResponder()
    }

    override func mouseDown(with event: NSEvent) {
        focusClick = nil
        super.mouseDown(with: event)
    }
}

@MainActor private final class PackageResultsScrollView: NSScrollView {
    override func scroll(_ clipView: NSClipView, to point: NSPoint) {
        // The focus engine tries to center the entire table before the click reaches its row.
        if (documentView as? PackageResultsTable)?.isTakingFocusFromClick == true { return }
        super.scroll(clipView, to: point)
    }
}
