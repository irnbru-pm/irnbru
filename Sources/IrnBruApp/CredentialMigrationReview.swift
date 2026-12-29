import AppKit
import SwiftUI
import IrnBruAuthorization
import IrnBruInstallation

extension ManagedPackage {
    var importScope: String? {
        switch self {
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
        case .aws: "Import supported access key pairs from ~/.aws/credentials and ~/.aws/config. Named SSO sessions appear separately. Renew console sessions in AWS CLI."
        case .gh: "Import configured accounts from hosts.yml and Keychain. macOS may request access. Existing Keychain entries stay in place."
        case .gcloud: "Import standard user logins from the default configuration. Service accounts and application default credentials stay separate."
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
        case .cf: "Any process that can read your Cloudflare profile can copy its saved tokens and make API requests as you."
        case .firebase: "A script that reads your Firebase CLI settings can use the saved refresh token to get new access tokens."
        case .fly: "Other apps running as you can copy the access token from ~/.fly/config.yml and reuse it to access Fly."
        case .railway: "A script that reads the login token in ~/.railway/config.json can access Railway as you."
        case .hog: "A process that can read PostHog’s credentials.json can copy your API key and use it outside the CLI."
        case .supabase: "If the CLI saved your token in ~/.supabase/access-token, other apps running as you can copy it and access your projects."
        case .vercel: "A script that reads the token in Vercel’s auth.json can use it to access your account."
        case .doctl: "Other apps running as you can copy access tokens from doctl’s configuration and reuse them for the corresponding accounts."
        case .keyring: "Scripts that can use the original keyring command may be able to request saved passwords by service and account name."
        case .jq: ""
        }
    }
}

@MainActor final class CredentialMigrationReview: NSObject {
    typealias Import = (ManagedPackage, @escaping @Sendable (Bool, String?) -> Void) -> Void
    typealias CancelLogin = @MainActor () -> Void
    typealias Login = @MainActor (String, @escaping @Sendable (String?) -> Void) -> CancelLogin
    private let login: Login
    private let importer: Import
    let views = NSStackView()
    private let details = NSPopover()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private struct Row {
        let tool: ManagedPackage
        let signIn: AWSProfiles.SignIn?
        var help: String {
            guard let signIn else { return tool.migrationHelp }
            let names = ([signIn.profile] + signIn.sharedProfiles).joined(separator: ", ")
            return "Profiles using \(signIn.session): \(names)\n\nSign in through AWS to save a new session in IrnBru’s protected Keychain. Your original AWS CLI session stays in place."
        }
        let box: NSButton?
        let status: NSTextField
        var imported = false
        var error: String?
    }
    private var rows: [Row] = []
    private var request: UUID?
    private var activeSignIn: (index: Int, cancel: CancelLogin)?
    var canCancelSignIn: Bool { activeSignIn != nil }
    var changed: () -> Void = {}
    var busy: Bool { request != nil }
    private var selectedIndices: [Int] { rows.indices.filter { !rows[$0].imported && rows[$0].box?.state == .on } }
    var selected: [ManagedPackage] { selectedIndices.map { rows[$0].tool } }
    var retrying: Bool { rows.contains { $0.error != nil && $0.box?.state == .on } }

    init(tools: [ManagedPackage], canImport: (ManagedPackage) -> Bool,
         signIns: [AWSProfiles.SignIn] = [], login: @escaping Login = CredentialMigrationReview.signIn,
         importer: @escaping Import) {
        self.login = login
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
        let intro = NSTextField(wrappingLabelWithString: !signIns.isEmpty
            ? "Sign in through your browser once per AWS SSO session. IrnBru saves new sessions in Keychain and leaves your existing logins in place. You’ll review other imports separately."
            : !candidates.isEmpty
            ? "Keep your accounts in IrnBru’s protected Keychain. You’ll review each import and decide separately whether to remove local copies."
            : "Sign in with your new tools to protect your credentials in IrnBru’s Keychain. Your existing logins stay in place.")
        intro.alignment = .center
        intro.font = .systemFont(ofSize: 15)
        intro.preferredMaxLayoutWidth = 660
        add(intro)
        views.setCustomSpacing(22, after: intro)

        let list = NSStackView()
        list.orientation = .vertical
        list.spacing = 0
        let height: CGFloat = 54
        var entries: [(ManagedPackage, AWSProfiles.SignIn?)] = []
        for tool in tools {
            if tool == .aws && !signIns.isEmpty {
                if candidates.contains(.aws) { entries.append((tool, nil)) }
                entries += signIns.map { (tool, $0) }
            } else {
                entries.append((tool, nil))
            }
        }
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
                .frame(width: 21, height: 21).foregroundStyle(.orange).accessibilityHidden(true))
            let status = NSTextField(labelWithString: signIn.map { "Sign in · " + $0.session } ?? (available ? (tool.importScope ?? tool.signIn) : tool.signIn))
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
            let label: NSView = available ? box : name
            let row = NSStackView(views: [mark, label, NSView(), status, info])
            row.spacing = 12
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
            row.heightAnchor.constraint(equalToConstant: height).isActive = true
            rows.append(Row(tool: tool, signIn: signIn, box: available ? box : nil, status: status))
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
            scroll.heightAnchor.constraint(equalToConstant: height * 4 + 6).isActive = true
            card.contentView = scroll
        } else {
            card.contentView = list
        }
        add(card)
        summary.font = .systemFont(ofSize: 12, weight: .medium)
        summary.alignment = .center
        add(summary)
        details.behavior = .transient
        update()
    }

    @objc private func showDetails(_ sender: NSButton) {
        let row = rows[sender.tag]
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        let detail = NSTextField(wrappingLabelWithString: [row.error, row.help].compactMap { $0 }.joined(separator: "\n\n"))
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
        for row in rows {
            row.box?.isEnabled = !busy && !row.imported
            row.box?.setAccessibilityHelp(row.status.stringValue + " " + row.help)
        }
        changed()
    }

    func start() {
        guard !busy, !selected.isEmpty else { return }
        run(selectedIndices[...])
    }

    private func run(_ remaining: ArraySlice<Int>) {
        guard let index = remaining.first else {
            request = nil
            summary.stringValue = "Selected credentials are now in Keychain. Check each account before relying on it."
            update()
            return
        }
        let tool = rows[index].tool
        let signIn = rows[index].signIn
        let id = UUID()
        request = id
        summary.stringValue = signIn.map { "Complete AWS sign-in for \($0.session) in your browser." }
            ?? "Review the import for \(tool.name) in IrnBru Helper."
        let complete: @Sendable (Bool, String?) -> Void = { [weak self] removed, error in
            Task { @MainActor in
                guard let self, self.request == id else { return }
                self.activeSignIn = nil
                self.rows[index].error = error
                if let error {
                    self.request = nil
                    self.rows[index].status.stringValue = signIn.map { "Retry · " + $0.session } ?? "Review needed"
                    self.rows[index].status.textColor = .systemOrange
                    self.summary.stringValue = error
                    self.update()
                    return
                }
                self.rows[index].imported = true
                self.rows[index].box?.state = .off
                let cleanup = tool == .gh ? "Plaintext removed · Keychain kept" : "Local copies removed"
                self.rows[index].status.stringValue = signIn.map { "Signed in · " + $0.session }
                    ?? (removed ? "Imported · " + cleanup : "Imported · Originals kept")
                self.rows[index].status.textColor = .secondaryLabelColor
                self.run(remaining.dropFirst())
            }
        }
        if let signIn {
            let cancel = login(signIn.profile) { complete(false, $0) }
            activeSignIn = (index, cancel)
            update()
        } else {
            update()
            importer(tool, complete)
        }
    }

    func cancelSignIn() {
        guard let activeSignIn else { return }
        let index = activeSignIn.index
        stopRequest()
        rows[index].box?.state = .off
        rows[index].error = nil
        rows[index].status.textColor = .secondaryLabelColor
        rows[index].status.stringValue = "Canceled · " + (rows[index].signIn?.session ?? "")
        summary.stringValue = "AWS sign-in canceled. Select the session again to retry."
        update()
    }

    private static func signIn(profile: String, reply: @escaping @Sendable (String?) -> Void) -> CancelLogin {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ManagedPackage.aws.command)
        process.arguments = ["sso", "login", "--profile", profile]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { child in
            reply(child.terminationStatus == 0 ? nil : "AWS sign-in for \(profile) didn’t finish. Retry or skip this session.")
        }
        do { try process.run() }
        catch { reply("Couldn’t open IrnBru’s AWS CLI. Check the installation and retry.") }
        return { if process.isRunning { process.terminate() } }
    }

    private func stopRequest() {
        // Invalidate the reply before terminating the launcher, even if a retry starts immediately.
        request = nil
        activeSignIn?.cancel()
        activeSignIn = nil
    }

    func disconnected() {
        guard busy else { return }
        stopRequest()
        summary.stringValue = "Connection lost. Check your accounts before retrying."
        update()
    }
}
