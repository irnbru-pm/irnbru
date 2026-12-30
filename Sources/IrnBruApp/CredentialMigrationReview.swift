import AppKit
import IrnBruCore
import SwiftUI
import IrnBruAuthorization
import IrnBruInstallation
import IrnBruUI

extension ManagedPackage {
    var importScope: String? {
        switch self {
        case .az: "All AzureCloud users"
        case .cf: "Default OAuth profile"
        case .doctl: "Default context"
        case .hog: "PostHog Cloud project"
        case .supabase: "Default profile"
        case .firebase: "All Firebase accounts"
        case .vercel: "Default Vercel login"
        case .fly: "Fly account"
        case .railway: "Production account"
        case .gh: "Saved GitHub accounts"
        case .aws: "Access keys"
        case .gcloud: "Google user accounts"
        default: nil
        }
    }

    var signIn: String {
        switch self {
        case .aws: "Set up in AWS CLI"
        case .gh, .gcloud, .cf, .fly, .hog, .doctl: rawValue + " auth login"
        case .az, .firebase, .railway, .supabase, .vercel: rawValue + " login"
        case .keyring: "Add entries in Keyring"
        case .jq: ""
        }
    }

    var migrationHelp: String {
        let details = switch self {
        case .az: "Import the entire AzureCloud CLI user cache and subscription selections together. Service principals stay separate."
        case .doctl: "Import the default context and its renewal token together. Use doctl auth login --context NAME for named contexts."
        case .hog: "Import a single US or EU Cloud project from Keychain. Shared or custom logins require a new sign-in."
        case .cf: "Import the default OAuth profile from Cloudflare’s encrypted or plaintext storage. Named profiles stay separate. After verification, you can remove the original default profile."
        case .aws: "Import supported access key pairs from ~/.aws/credentials and ~/.aws/config. Named SSO sessions appear separately. Renew console sessions in AWS CLI."
        case .gh: "Import configured accounts from hosts.yml and Keychain. macOS asks only when an item requires approval. After verification, you can remove the original GitHub CLI Keychain entries."
        case .gcloud: "Import standard user logins from the default configuration. Service accounts and application default credentials stay separate."
        case .supabase: "Import the default CLI token from Keychain or the fallback file. macOS asks only when the item requires approval. Project passwords stay separate."
        case .firebase: "Import all saved accounts together. Project selections are copied if managed settings are absent. Google application default credentials stay separate."
        case .vercel: "Import the login in the default macOS configuration directory. Custom directories and team settings stay in place."
        case .fly: "Import the saved Fly login. You can remove just the account token after verification."
        case .railway: "Import the production login and copy project links if you have no managed settings yet. Staging and development logins stay separate."
        case .keyring: "Add the entries you need in IrnBru’s Keyring."
        default: "Sign in again with the protected tool. Your original login stays in place."
        }
        return exposure + "\n\n" + details
    }

    private var exposure: String {
        switch self {
        case .gh: "A script running as you can ask the original gh for your token with gh auth token, even when it’s stored in Keychain."
        case .aws: "Other apps running as you can read plaintext access keys in ~/.aws/credentials and use them outside IrnBru."
        case .gcloud: "A script running as you can ask the original gcloud for an access token using your saved Google Cloud login."
        case .az: "A script running as you can use your cached Azure login to request an access token with az account get-access-token."
        case .cf: "The original Cloudflare CLI can use your saved profile outside IrnBru’s approval rules."
        case .firebase: "A script that reads your Firebase CLI settings can use the saved refresh token to get new access tokens."
        case .fly: "Other apps running as you can copy the access token from ~/.fly/config.yml and reuse it to access Fly."
        case .railway: "A script that reads the login token in ~/.railway/config.json can access Railway as you."
        case .hog: "The original PostHog CLI can use a saved project login outside IrnBru’s approval rules."
        case .supabase: "If the CLI saved your token in ~/.supabase/access-token, other apps running as you can copy it and access your projects."
        case .vercel: "A script that reads the token in Vercel’s auth.json can use it to access your account."
        case .doctl: "Other apps running as you can copy access tokens from doctl’s configuration and reuse them for the corresponding accounts."
        case .keyring: "Scripts that can use the original keyring command may be able to request saved passwords by service and account name."
        case .jq: ""
        }
    }
}

@MainActor final class CredentialMigrationReview: NSObject {
    typealias Import = ([CredentialBatch.Item], Bool, @escaping @Sendable ([CredentialBatch.Outcome], String?) -> Void) -> Void
    private let removalRow = NSStackView()
    private var listHeight: NSLayoutConstraint?
    private var rowHeight: CGFloat = 54
    private let removal = NSButton(checkboxWithTitle: "Remove original credentials after verified import", target: nil, action: nil)
    var removeOriginals: Bool { removal.state == .on }
    private let importer: Import
    let views = NSStackView()
    private let details = NSPopover()
    private let intro = NSTextField(wrappingLabelWithString: "")
    private let summary = NSTextField(wrappingLabelWithString: "")
    private struct Row {
        let tool: ManagedPackage
        let signIn: AWSProfiles.SignIn?
        var help: String {
            guard let signIn else { return tool.migrationHelp }
            let names = ([signIn.profile] + signIn.sharedProfiles).joined(separator: ", ")
            return "Profiles using \(signIn.session): \(names)\n\nIrnBru imports the matching cached session into Keychain. Your profiles stay in place. If the session is missing, expired or skipped, IrnBru may ask you to sign in on first use."
        }
        let box: NSButton?
        let status: NSTextField
        let icon: NSImageView
        let name: NSTextField
        let originalStatus: String
        let container: NSStackView

        @MainActor func show(_ text: String, symbol: String, tint: NSColor, detail: String? = nil) {
            icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon.contentTintColor = tint
            icon.isHidden = false
            status.stringValue = text + (signIn.map { " · " + $0.session } ?? "")
            status.toolTip = detail ?? status.stringValue
            status.font = .systemFont(ofSize: 13, weight: .medium)
            status.textColor = .labelColor
            box?.isHidden = result != nil
            name.isHidden = result == nil
        }
        var result: CredentialMigrationResult?
        var warning: String?
        var error: String?
    }
    private var rows: [Row] = []
    private var request: UUID?
    private(set) var stopped = false
    var changed: () -> Void = {}
    var busy: Bool { request != nil }
    private var selectedIndices: [Int] { rows.indices.filter { rows[$0].result == nil && rows[$0].box?.state == .on } }
    var selected: [ManagedPackage] { selectedIndices.map { rows[$0].tool } }
    var retrying: Bool { rows.contains { $0.error != nil && $0.box?.state == .on } }

    init(tools: [ManagedPackage], canImport: (ManagedPackage) -> Bool,
         signIns: [AWSProfiles.SignIn] = [], hasLogin: (ManagedPackage) -> Bool = { _ in false },
         importer: @escaping Import) {
        self.importer = importer
        super.init()
        views.orientation = .vertical
        views.alignment = .leading
        views.spacing = 10
        func add(_ view: NSView) {
            views.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: views.widthAnchor).isActive = true
        }
        let candidates = Set(tools.filter { $0.importScope != nil && canImport($0) })
        if candidates.isEmpty && signIns.isEmpty {
            intro.stringValue = "Sign in with your new tools to protect your credentials in IrnBru’s Keychain. Your existing logins stay in place."
        }
        intro.isHidden = intro.stringValue.isEmpty
        intro.alignment = .center
        intro.font = .systemFont(ofSize: 15)
        intro.preferredMaxLayoutWidth = 660
        add(intro)
        views.setCustomSpacing(22, after: intro)

        let list = NSStackView()
        list.orientation = .vertical
        list.spacing = 0
        var entries: [(ManagedPackage, AWSProfiles.SignIn?)] = []
        for tool in tools {
            if tool == .aws && !signIns.isEmpty {
                if candidates.contains(.aws) { entries.append((tool, nil)) }
                entries += signIns.map { (tool, $0) }
            } else {
                entries.append((tool, nil))
            }
        }
        if intro.isHidden && entries.count > 4 { rowHeight = 51 }
        for (index, entry) in entries.enumerated() {
            let (tool, signIn) = entry
            if index > 0 {
                let divider = NSBox()
                divider.boxType = .separator
                list.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
            }
            let box = NSButton(checkboxWithTitle: signIn == nil ? tool.name : "AWS SSO", target: self, action: #selector(update))
            box.font = .systemFont(ofSize: 14, weight: .semibold)
            let available = signIn != nil || candidates.contains(tool)
            box.state = available ? .on : .off
            let mark = NSHostingView(rootView: ToolMark(name: tool == .keyring ? "key.fill" : tool.rawValue)
                .frame(width: 21, height: 21).foregroundStyle(Color(nsColor: .irnBruAccentInk)).accessibilityHidden(true))
            let fallback = !available && hasLogin(tool) ? "Sign in again · " + tool.signIn : tool.signIn
            let status = NSTextField(labelWithString: signIn.map { "Import · " + $0.session } ?? (available ? (tool.importScope ?? tool.signIn) : fallback))
            status.lineBreakMode = .byTruncatingTail
            status.toolTip = signIn?.session
            status.textColor = .secondaryLabelColor
            if !available, tool != .keyring, tool != .aws {
                status.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
                status.isSelectable = true
            }
            let info = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Details for \(tool.name)")!,
                                target: self, action: #selector(showDetails))
            info.toolTip = "Details for " + tool.name
            info.tag = index
            info.isBordered = false
            info.contentTintColor = .secondaryLabelColor
            let name = NSTextField(labelWithString: tool.name)
            name.font = box.font
            let icon = NSImageView()
            icon.isHidden = true
            icon.setAccessibilityElement(false)
            icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
            name.stringValue = box.title
            name.isHidden = available
            box.isHidden = !available
            let row = NSStackView(views: [mark, box, name, NSView(), icon, status, info])
            row.setCustomSpacing(5, after: icon)
            if !available && [.cf, .az, .doctl, .hog].contains(tool) {
                let signInButton = NSButton(title: "Sign In…", target: self, action: #selector(openLogin))
                signInButton.tag = index
                signInButton.toolTip = "Open the managed login in Terminal. Your original account stays in place."
                row.insertArrangedSubview(signInButton, at: 6)
            }
            row.spacing = 12
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
            row.heightAnchor.constraint(equalToConstant: rowHeight).isActive = true
            rows.append(Row(tool: tool, signIn: signIn, box: available ? box : nil, status: status,
                            icon: icon, name: name, originalStatus: status.stringValue, container: row))
        }
        let card = NSBox()
        card.boxType = .custom
        card.cornerRadius = 12
        card.borderWidth = 0
        card.fillColor = .labelColor.withAlphaComponent(0.05)
        card.contentViewMargins = .zero
        if entries.count > 4 {
            let scroll = NSScrollView()
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            list.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = list
            list.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            list.topAnchor.constraint(equalTo: scroll.contentView.topAnchor).isActive = true
            listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
            listHeight?.isActive = true
            card.contentView = scroll
        } else {
            card.contentView = list
        }
        add(card)
        if !selected.isEmpty {
            removal.state = .on
            removal.target = self
            removal.action = #selector(update)
            removal.toolTip = "Keeping originals lets other tools use them outside IrnBru."
            removalRow.addArrangedSubview(removal)
            removalRow.addArrangedSubview(NSView())
            removalRow.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
            add(removalRow)
            views.setCustomSpacing(18, after: card)
        }
        summary.font = .systemFont(ofSize: 12, weight: .medium)
        summary.alignment = .center
        summary.isHidden = true
        add(summary)
        details.behavior = .transient
        update()
    }

    @objc private func openLogin(_ sender: NSButton) {
        let tool = rows[sender.tag].tool
        guard !busy else { return }
        guard let url = Bundle.main.url(forResource: "Login-" + tool.rawValue, withExtension: "command") else {
            summary.stringValue = "Run /opt/bru/bin/" + tool.signIn + " in Terminal."
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
                                configuration: .init()) { [weak self] _, error in
            Task { @MainActor in
                guard let self, !self.busy else { return }
                self.summary.stringValue = error == nil
                    ? "Finish sign-in in Terminal or press Control-C to cancel. You can continue here at any time."
                    : "Run /opt/bru/bin/" + tool.signIn + " in Terminal."
            }
        }
    }

    @objc private func showDetails(_ sender: NSButton) {
        let row = rows[sender.tag]
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        let detail = NSTextField(wrappingLabelWithString: [row.error, row.warning, row.help].compactMap { $0 }.joined(separator: "\n\n"))
        detail.preferredMaxLayoutWidth = 340
        body.addArrangedSubview(detail)
        if row.tool != .keyring, row.tool != .aws {
            let code = NSTextField(labelWithString: "/opt/bru/bin/" + row.tool.signIn)
            code.isSelectable = true
            code.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            body.addArrangedSubview(code)
        }
        let controller = NSViewController()
        controller.view = body
        body.setFrameSize(body.fittingSize)
        details.contentViewController = controller
        details.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    @objc private func update() {
        intro.isHidden = intro.stringValue.isEmpty
        summary.isHidden = summary.stringValue.isEmpty
        // Reserve space for the status messages only while they're shown.
        let visibleRows = intro.isHidden ? min(rows.count, 6) : 4
        listHeight?.constant = CGFloat(visibleRows) * (rowHeight + 1)
        removal.isEnabled = !busy && !selected.isEmpty
        removalRow.isHidden = rows.allSatisfy { $0.box == nil || $0.result != nil }
        for row in rows {
            row.box?.isEnabled = !busy && row.result == nil
            let help = row.status.stringValue + " " + (row.error ?? row.warning ?? row.help)
            row.box?.setAccessibilityHelp(help)
            row.name.setAccessibilityHelp(help)
        }
        changed()
    }

    func start() {
        guard !busy, !selected.isEmpty else { return }
        stopped = false
        intro.font = .systemFont(ofSize: 15, weight: .medium)
        intro.textColor = .labelColor
        for row in rows where row.result == nil && row.box != nil {
            if row.box?.state == .on {
                row.show("Waiting", symbol: "clock", tint: .secondaryLabelColor)
            } else if row.error == nil {
                row.icon.isHidden = true
                row.status.stringValue = row.originalStatus
                row.status.toolTip = row.signIn?.session
            }
        }
        let indices = selectedIndices
        let items = indices.map { CredentialBatch.Item(tool: rows[$0].tool.rawValue, profile: rows[$0].signIn?.profile) }
        let id = UUID()
        request = id
        intro.stringValue = "Review the selected credentials in IrnBru Helper."
        summary.stringValue = "Waiting for approval and import…"
        update()
        importer(items, removeOriginals) { [weak self] outcomes, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.request = nil
                if let error {
                    self.batchStopped(error)
                    return
                }
                self.finish(indices, outcomes)
            }
        }
    }

    private func finish(_ indices: [Int], _ outcomes: [CredentialBatch.Outcome]) {
        for (offset, index) in indices.enumerated() {
            guard offset < outcomes.count else {
                batchStopped("Incomplete response. Check your accounts before retrying.", uncertain: true)
                return
            }
            let outcome = outcomes[offset]
            let result = outcome.result
            let warning = outcome.warning
            guard result != .failed else {
                stop(at: index, outcome.error ?? "The helper couldn’t complete this import.")
                return
            }
            rows[index].error = nil
            rows[index].result = result
            rows[index].box?.state = .off
            rows[index].warning = warning
            let completed = rows[index]
            if result == .signInOnFirstUse {
                completed.show("Sign in on first use", symbol: "person.crop.circle", tint: .secondaryLabelColor)
            } else if let warning {
                completed.show("Imported · Review cleanup", symbol: "exclamationmark.triangle.fill",
                               tint: .reviewWarning, detail: warning)
            } else {
                completed.show(result == .removed ? "Imported · Local copies removed" : "Imported · Originals kept",
                               symbol: "checkmark.circle.fill", tint: .systemGreen)
            }
        }
        intro.stringValue = "Selected imports finished"
        summary.stringValue = rows.contains { $0.warning != nil }
            ? "Select ⓘ beside each highlighted item to review what remains."
            : rows.contains { $0.result == .signInOnFirstUse }
            ? "No cached session was found for some AWS profiles. Sign in when you first use them."
            : "Selected credentials are now in Keychain. Check each account before relying on it."
        update()

    }

    private func batchStopped(_ message: String, uncertain: Bool = false) {
        stopped = true
        intro.stringValue = uncertain ? "Import interrupted" : "Import didn’t start"
        summary.stringValue = message
        for index in selectedIndices {
            rows[index].error = message
            rows[index].show(uncertain ? "Check status" : "Not started", symbol: uncertain ? "questionmark.circle" : "clock", tint: .secondaryLabelColor)
        }
        update()
    }

    private func stop(at index: Int, _ message: String) {
        stopped = true
        rows[index].error = message
        let failed = rows[index]
        failed.show("Failed", symbol: "xmark.circle.fill", tint: .systemRed, detail: message)
        for i in selectedIndices where i > index && rows[i].error == nil {
            rows[i].show("Not started", symbol: "clock", tint: .secondaryLabelColor)
        }
        intro.font = .systemFont(ofSize: 15, weight: .semibold)
        intro.textColor = .labelColor
        intro.stringValue = "Import stopped at " + failed.name.stringValue
        summary.stringValue = message
        failed.container.scrollToVisible(failed.container.bounds)
        update()
        NSAccessibility.post(element: views, notification: .announcementRequested,
                             userInfo: [.announcement: intro.stringValue + ". " + message,
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    func disconnected() {
        guard busy else { return }
        request = nil
        batchStopped("Connection lost. Check your accounts before retrying.", uncertain: true)
    }
}
