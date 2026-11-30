import AppKit
import SwiftUI
import IrnBruCore
import IrnBruAuthorization

@MainActor final class AWSCredentialView: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    let view = NSStackView()
    let status = SetupStatusField(wrappingLabelWithString: "")
    private static let emptyProfileMessage: NSAttributedString = {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let text = NSMutableAttributedString(
            string: "No AWS profiles found. Run aws login to sign in through your browser, or add access keys.",
            attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        )
        text.addAttribute(.font, value: NSFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular),
                          range: (text.string as NSString).range(of: "aws login"))
        return text
    }()
    private let table = ContextMenuTableView()
    private let importButton = NSButton(title: "Import Selected Profile…", target: nil, action: nil)
    private let credentialActions = NSSegmentedControl()
    let refreshItem = NSToolbarItem(itemIdentifier: .init("RefreshAWSProfiles"))
    private let compact: Bool
    private let refreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private var rows: [AWSProfileRow] = []
    private var request = UUID()
    private var busy = false
    private let peer: () -> EngineService?
    init(compact: Bool = false, peer: @escaping () -> EngineService?) {
        self.compact = compact
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        let columns = compact ? [("Profile", 110.0), ("Type", 115.0), ("Credentials", 200.0)] : [("Profile", 160.0), ("Type", 180.0), ("Credentials", 300.0)]
        for (name, width) in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(name))
            column.title = name; column.width = width
            table.addTableColumn(column)
        }
        table.delegate = self; table.dataSource = self; table.rowHeight = 30
        table.usesAlternatingRowBackgroundColors = true
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu
        table.setAccessibilityLabel("AWS profiles")
        let scroll = CredentialTableScrollView()
        scroll.configure(table: table)
        view.addArrangedSubview(scroll)
        scroll.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        importButton.target = self; importButton.action = #selector(importProfile)
        refreshButton.target = self; refreshButton.action = #selector(refresh)
        if compact {
            importButton.title = "Import Profile…"
            view.addArrangedSubview(NSStackView(views: [importButton, refreshButton]))
            view.addArrangedSubview(status)
        } else {
            refreshItem.label = "Refresh AWS Profiles"; refreshItem.toolTip = refreshItem.label
            refreshItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: refreshItem.label)
            refreshItem.target = self; refreshItem.action = #selector(refresh)
            refreshItem.autovalidates = false
            credentialActions.segmentCount = 2
            credentialActions.trackingMode = .momentary
            credentialActions.segmentStyle = .rounded
            credentialActions.target = self
            credentialActions.action = #selector(performCredentialAction(_:))
            let actions = [("plus", "Add / Replace Credentials…"), ("minus", "Delete Credentials…")]
            for (index, action) in actions.enumerated() {
                let (symbol, title) = action
                credentialActions.setImage(NSImage(systemSymbolName: symbol, accessibilityDescription: title), forSegment: index)
                credentialActions.setToolTip(title, forSegment: index)
                credentialActions.setWidth(24, forSegment: index)
            }
            let controls = NSStackView()
            controls.addView(credentialActions, in: .leading)
            controls.addView(status, in: .leading)
            controls.addView(importButton, in: .trailing)
            view.addArrangedSubview(controls)
            controls.widthAnchor.constraint(equalTo: view.widthAnchor).isActive = true
        }
        updateButtons()
    }
    var selectionChanged: ((String?) -> Void)?
    private var selected: AWSProfileRow? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = rows[row]
        let id = tableColumn!.identifier
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? NSTableCellView()
        cell.identifier = id
        if cell.textField == nil {
            let label = NSTextField(labelWithString: "")
            label.lineBreakMode = .byTruncatingTail; label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label); cell.textField = label
            NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6), label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6), label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        }
        cell.textField?.stringValue = id.rawValue == "Profile" ? item.name : id.rawValue == "Type" ? item.kind : item.status
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateButtons() }
    private func updateButtons() {
        selectionChanged?(selected?.name)
        importButton.isEnabled = !busy && selected?.importDigest != nil
        importButton.isHidden = !compact && selected?.importDigest == nil
        refreshItem.isEnabled = !busy
        if !compact {
            credentialActions.isEnabled = !busy
            credentialActions.setEnabled(selected?.hasStoredCredentials == true, forSegment: 1)
        }
        refreshButton.isEnabled = !busy
    }
    func invalidate() {
        request = UUID(); rows = []; busy = false; table.reloadData(); (table.enclosingScrollView as? CredentialTableScrollView)?.updateRowCount(); updateButtons()
        status.stringValue = "Connect to the helper to view AWS profiles."
    }
    @objc func refresh() {
        guard !busy, let peer = peer() else { return }
        let id = UUID(); request = id
        let selection = selected?.name
        busy = true; updateButtons(); status.stringValue = "Loading profiles…"
        peer.awsProfiles { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.busy = false
                if let data, data.count <= 512 * 1024, let rows = try? JSONDecoder().decode([AWSProfileRow].self, from: data) {
                    self.rows = rows; self.table.reloadData(); (self.table.enclosingScrollView as? CredentialTableScrollView)?.updateRowCount()
                    if let index = rows.firstIndex(where: { $0.name == selection }) ?? (rows.isEmpty ? nil : 0) {
                        self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                    }
                    if rows.isEmpty && self.compact {
                        self.status.attributedStringValue = Self.emptyProfileMessage
                    } else {
                        self.status.stringValue = rows.isEmpty ? "No AWS profiles found." : ""
                    }
                } else {
                    self.rows = []; self.table.reloadData(); (self.table.enclosingScrollView as? CredentialTableScrollView)?.updateRowCount()
                    self.status.reportError(failure ?? "AWS profiles unavailable.")
                }
                self.updateButtons()
            }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard let self, self.request == id, self.busy else { return }
            self.request = UUID(); self.busy = false; self.rows = []; self.table.reloadData(); (self.table.enclosingScrollView as? CredentialTableScrollView)?.updateRowCount(); self.updateButtons()
            self.status.reportError("AWS profile discovery timed out. Try Refresh.")
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard !busy, let row = selected, row.hasStoredCredentials == true else { return }
        let item = menu.addItem(withTitle: "Delete Credentials…", action: #selector(deleteCredentials(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = row.name
    }
    @objc private func performCredentialAction(_ sender: NSSegmentedControl) {
        switch sender.selectedSegment {
        case 0: add()
        case 1: deleteSelectedCredentials()
        default: break
        }
    }
    private func deleteSelectedCredentials() {
        guard let row = selected, row.hasStoredCredentials == true else { return }
        confirmDeletion(of: row.name)
    }
    @objc private func deleteCredentials(_ sender: NSMenuItem) {
        guard let profile = sender.representedObject as? String else { return }
        confirmDeletion(of: profile)
    }
    private func confirmDeletion(of profile: String) {
        guard !busy, let peer = peer(),
              let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Delete credentials for AWS profile ‘\(profile)’?"
        alert.informativeText = "This removes the credentials stored for this profile in IrnBru’s Keychain. Profiles defined in ~/.aws will still appear in the list."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete Credentials").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertSecondButtonReturn, let self else { return }
            self.busy = true
            self.updateButtons()
            self.status.stringValue = "Deleting credentials for \(profile)…"
            peer.deleteAWSCredential(profile) { [weak self] error in
                Task { @MainActor in self?.completed(error) }
            }
        }
    }
    @objc private func importProfile() {
        guard let row = selected, let digest = row.importDigest, let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Import AWS profile ‘\(row.name)’?"
        alert.informativeText = "Copy this profile’s access keys into IrnBru’s protected Keychain, replacing any stored keys for this profile. ~/.aws/credentials takes precedence over ~/.aws/config. Source files stay unchanged; plaintext keys remain readable until you remove them."
        alert.addButton(withTitle: "Import and Replace"); alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            self?.busy = true; self?.updateButtons(); self?.status.stringValue = "Importing \(row.name)…"
            peer.importAWSProfile(row.name, digest: digest) { [weak self] error in
                Task { @MainActor in self?.completed(error) }
            }
        }
    }
    private func completed(_ error: String?) {
        busy = false; updateButtons()
        if let error { status.reportError(error) } else { refresh() }
    }
    private func add() {
        guard let peer = peer(), let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert(); alert.messageText = "Save AWS profile credentials?"
        alert.informativeText = "Stores a long-lived access key pair for the named profile. Existing keys for that profile are replaced; source files and authorization policies stay unchanged. Role profiles use their source profile’s credentials."
        alert.addButton(withTitle: "Save Credentials"); alert.addButton(withTitle: "Cancel")
        let profile = NSTextField(), access = NSTextField(), secret = NSSecureTextField()
        profile.stringValue = selected?.canStore == true ? selected!.name : ""
        profile.placeholderString = "Profile name (e.g. work)"; profile.setAccessibilityLabel("AWS profile name")
        access.placeholderString = "Access key ID"; access.setAccessibilityLabel("AWS access key ID")
        secret.placeholderString = "Secret access key"; secret.setAccessibilityLabel("AWS secret access key")
        let fields = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
        for (index, field) in [profile, access, secret].enumerated() {
            field.frame = NSRect(x: 0, y: 72 - index * 36, width: 360, height: 28); fields.addSubview(field)
        }
        profile.nextKeyView = access; access.nextKeyView = secret
        alert.accessoryView = fields; alert.window.initialFirstResponder = profile
        alert.beginSheetModal(for: window) { [weak self] result in
            guard result == .alertFirstButtonReturn else { return }
            guard (try? AWSProfiles.key(profile.stringValue)) != nil, !access.stringValue.isEmpty, !secret.stringValue.isEmpty,
                  let data = try? JSONEncoder().encode(AWSCredentials(accessKeyID: access.stringValue, secretAccessKey: secret.stringValue)) else { self?.status.reportError("A valid profile name and both access key fields are required."); return }
            access.stringValue = ""; secret.stringValue = ""
            self?.busy = true; self?.updateButtons()
            peer.saveAWSCredential(data, profile: profile.stringValue) { [weak self] error in Task { @MainActor in self?.completed(error) } }
        }
    }
}

struct AWSSignInOptions: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(["aws login", "aws sso login"], id: \.self) { command in
                HStack {
                    Text("$ " + command)
                        .textSelection(.enabled)
                    Spacer()
                    CopyCommandButton(command: command)
                }
            }
            Text("# or import keys below")
                .foregroundStyle(.white.opacity(0.65))
        }
        .font(.system(.body, design: .monospaced))
        .foregroundStyle(.white)
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(TerminalPanelFill(), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if colorScheme == .dark {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(.black, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}
