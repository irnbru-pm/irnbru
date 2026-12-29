import AppKit
import SwiftUI
import IrnBruInstallation

struct SignOutTool: Sendable {
    let package: ManagedPackage
    let executable: String?

    static func original(_ package: ManagedPackage, paths: [String]) -> String? {
        let names: [String]
        switch package {
        case .cf: names = ["cloudflare"] // cf can also be Cloud Foundry.
        case .fly: names = ["flyctl"]
        case .vercel: names = ["vercel", "vc"]
        default: names = [package.rawValue]
        }
        for directory in paths where directory.hasPrefix("/") {
            for name in names {
                let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
                guard let path = realpath(url.path, nil) else { continue }
                defer { free(path) }
                guard let resolved = String(validatingCString: path),
                      !resolved.lowercased().hasPrefix("/opt/bru/"), !url.path.lowercased().hasPrefix("/opt/bru/"),
                      resolved.rangeOfCharacter(from: .controlCharacters) == nil,
                      FileManager.default.isExecutableFile(atPath: resolved),
                      (try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                return resolved
            }
        }
        return nil
    }

    private var exposure: String {
        switch package {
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

    var explanation: String { exposure + "\n\n" + guidance.detail }

    var guidance: (arguments: String?, detail: String) {
        switch package {
        case .gh: ("auth logout", "gh 2.106+ attempts to revoke recognized CLI OAuth tokens, affecting copies. Older versions only sign out locally. Revoke personal tokens in GitHub Settings.")
        case .aws: ("sso logout", "This command clears cached SSO sessions across all profiles. It leaves access keys in place. After migration, import the keys you need into IrnBru and remove plaintext copies separately. Rotate or deactivate exposed keys in IAM.")
        case .gcloud: ("auth revoke", "Revokes the active user’s grant. For service accounts this only removes local access. Disable exposed keys in Google Cloud IAM.")
        case .az: ("logout", "Signs out the active account. Repeat for other accounts and rotate exposed service principal secrets in Microsoft Entra.")
        case .cf: ("auth logout", "Signs out the default profile. Repeat with --profile for other profiles. Revoke API tokens in Cloudflare.")
        case .firebase: ("logout", "Signs out of Firebase CLI. Check other Google accounts and revoke any separate CI tokens.")
        case .fly: ("auth logout", "Signs out the current Fly session. Revocation can affect other copies of that token. Review separate deploy tokens.")
        case .railway: ("logout", "Clears the CLI login. Review account and project tokens separately in Railway.")
        case .hog: ("auth logout --all", "Removes all saved PostHog logins. Revoke personal API keys separately in PostHog.")
        case .supabase: ("logout", "Removes the saved login. Revoke exposed access tokens in Supabase account settings.")
        case .vercel: ("logout", "Signs out of Vercel CLI. Review any separate access tokens in account settings.")
        case .doctl: (nil, "Run doctl auth list, then doctl auth remove --context NAME for each context. Revoke exposed tokens in DigitalOcean.")
        case .keyring: (nil, "Keyring has no global sign-out. Review individual services and rotate exposed secrets with each provider.")
        case .jq: (nil, "")
        }
    }

    var command: String? {
        guard let executable, let arguments = guidance.arguments else { return nil }
        return Self.quote(executable) + " " + arguments
    }
    static func quote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Terminal owns the TTY. Only fixed status words return to the wizard.
struct SignOutRun {
    let directory: URL
    let script: URL
    let tools: [SignOutTool]

    init(_ selected: [SignOutTool]) throws {
        let fm = FileManager.default
        tools = selected
        directory = fm.temporaryDirectory.appendingPathComponent("IrnBru-" + UUID().uuidString)
        script = directory.appendingPathComponent("Sign Out.command")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var text = """
        #!/bin/sh
        umask 077
        cd \(SignOutTool.quote(directory.path)) || exit 1
        /usr/bin/touch started
        trap 'exit 130' HUP INT TERM
        trap '/usr/bin/touch done' EXIT

        """
        for tool in tools {
            guard let command = tool.command else { continue }
            text += """
            test -f "Sign Out.command" && test ! -e stop || exit 130
            printf '%s\\n' 'Signing out · \(tool.package.name)'
            \(command)
            result=$?
            case "$result" in
              0) echo completed ;;
              129|130|143) exit 130 ;;
              *) echo failed ;;
            esac > \(tool.package.rawValue)

            """
        }
        text += "echo 'Review the output above, then return to IrnBru.'\n"
        guard fm.createFile(atPath: script.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o700]) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path) }
    func completed(_ tool: SignOutTool) -> Bool {
        (try? String(contentsOf: directory.appendingPathComponent(tool.package.rawValue), encoding: .utf8)) == "completed\n"
    }
    func stop() throws { try Data().write(to: directory.appendingPathComponent("stop")) }
    func clean() { try? FileManager.default.removeItem(at: directory) }
}

@MainActor final class SignOutReview: NSObject {
    let tools: [SignOutTool]
    let views = NSStackView()
    let copy = NSButton(title: "Copy Commands", target: nil, action: nil)
    private(set) var stopping = false
    private let details = NSPopover()
    private let summary = NSTextField(wrappingLabelWithString: "")
    private var rows: [(tool: SignOutTool, box: NSButton, status: NSTextField)] = []
    private var current: SignOutRun?
    var changed: () -> Void = {}
    var busy: Bool { current != nil }
    private(set) var reviewed = false
    private var failed: Set<ManagedPackage> = []
    var retrying: Bool { !selected.isEmpty && selected.allSatisfy { failed.contains($0.package) } }
    var selected: [SignOutTool] { rows.filter { $0.box.state == .on }.map(\.tool) }
    var preview: String { selected.compactMap(\.command).joined(separator: "\n") }

    init(tools: [SignOutTool], hasLogin: (ManagedPackage) -> Bool) {
        self.tools = tools
        super.init()
        views.orientation = .vertical
        views.alignment = .leading
        views.spacing = 10
        func add(_ view: NSView) {
            views.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: views.widthAnchor).isActive = true
        }
        let intro = NSTextField(wrappingLabelWithString: "We recommend signing out. Other apps could reuse your old tools’ credentials.\nWhen you sign back in, IrnBru protects your credentials in Keychain.")
        intro.alignment = .center
        intro.font = .systemFont(ofSize: 15)
        intro.preferredMaxLayoutWidth = 660
        intro.setContentCompressionResistancePriority(.required, for: .vertical)
        add(intro)
        views.setCustomSpacing(22, after: intro)

        let list = NSStackView()
        list.orientation = .vertical
        list.spacing = 0
        let height: CGFloat = 54
        for (index, tool) in tools.enumerated() {
            if index > 0 {
                let divider = NSBox()
                divider.boxType = .separator
                list.addArrangedSubview(divider)
                divider.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
            }
            let box = NSButton(checkboxWithTitle: tool.package.name, target: self, action: #selector(update))
            box.font = .systemFont(ofSize: 14, weight: .semibold)
            box.state = tool.command != nil && hasLogin(tool.package) ? .on : .off
            let mark = NSHostingView(rootView: ToolMark(name: tool.package == .keyring ? "key.fill" : tool.package.rawValue)
                .frame(width: 21, height: 21).foregroundStyle(.orange).accessibilityHidden(true))
            let status = NSTextField(labelWithString: tool.command == nil ? (tool.guidance.arguments == nil ? "Manual steps" : "Original CLI not found") : "")
            status.textColor = .secondaryLabelColor
            if let path = tool.executable, let arguments = tool.guidance.arguments {
                status.stringValue = (path as NSString).lastPathComponent + " " + arguments
                status.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            }
            let info = NSButton(image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: "Details for \(tool.package.name)")!,
                                target: self, action: #selector(showDetails))
            info.tag = index
            info.isBordered = false
            info.contentTintColor = .secondaryLabelColor
            let row = NSStackView(views: [mark, box, NSView(), status, info])
            row.spacing = 12
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -32).isActive = true
            row.heightAnchor.constraint(equalToConstant: height).isActive = true
            rows.append((tool, box, status))
        }
        let card = NSBox()
        card.boxType = .custom
        card.cornerRadius = 12
        card.borderWidth = 0
        card.fillColor = .labelColor.withAlphaComponent(0.05)
        card.contentViewMargins = .zero
        if tools.count > 4 {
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
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy Commands")
        copy.imagePosition = .imageLeading
        copy.bezelStyle = .rounded
        copy.target = self
        copy.action = #selector(copyCommands)
        add(NSStackView(views: [summary, NSView(), copy]))
        details.behavior = .transient
        update()
    }

    @objc private func showDetails(_ sender: NSButton) {
        let tool = tools[sender.tag]
        let body = NSStackView()
        body.orientation = .vertical
        body.alignment = .leading
        body.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        if let command = tool.command {
            let code = NSTextField(wrappingLabelWithString: command)
            code.lineBreakMode = .byCharWrapping
            code.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            code.isSelectable = true
            code.preferredMaxLayoutWidth = 340
            body.addArrangedSubview(code)
        }
        let detail = NSTextField(wrappingLabelWithString: tool.explanation)
        detail.preferredMaxLayoutWidth = 340
        body.addArrangedSubview(detail)
        if tool.package == .aws {
            let link = NSButton(title: "Manage access keys in IAM ↗", target: self, action: #selector(iam))
            link.isBordered = false
            link.contentTintColor = .linkColor
            body.addArrangedSubview(link)
        }
        let controller = NSViewController()
        controller.view = body
        body.setFrameSize(body.fittingSize)
        details.contentViewController = controller
        details.show(relativeTo: sender.bounds, of: sender, preferredEdge: .maxX)
    }

    @objc private func iam() {
        NSWorkspace.shared.open(URL(string: "https://console.aws.amazon.com/iam/home#/security_credentials")!)
    }
    @objc private func update() {
        for row in rows {
            row.box.isEnabled = !busy && row.tool.command != nil
            row.box.setAccessibilityHelp(row.status.stringValue + " " + row.tool.explanation)
        }
        copy.isEnabled = !busy && !selected.isEmpty
        summary.stringValue = busy ? "Finish the prompts in Terminal before continuing." : ""
        changed()
    }
    @objc private func copyCommands() {
        guard !busy, !preview.isEmpty else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(preview, forType: .string) {
            reviewed = true
            update()
            summary.stringValue = "Copied. Run in Terminal and check the results before continuing."
        }
    }
    func stop() {
        if stopping { stopTracking(); return }
        if let current {
            do {
                try current.stop()
                if current.exists("started") && !current.exists("done") {
                    summary.stringValue = "Finish or cancel the active command in Terminal."
                    stopping = true
                    changed()
                } else { finish(current, stopped: true) }
            } catch { summary.stringValue = "Couldn’t stop the queue. Check Terminal." }
        }
    }
    func launch() {
        guard !busy, !selected.isEmpty else { return }
        do {
            guard selected.allSatisfy({ item in
                guard let path = item.executable, let actual = realpath(path, nil) else { return false }
                defer { free(actual) }
                return String(validatingCString: actual) == path && FileManager.default.isExecutableFile(atPath: path)
            }) else {
                summary.stringValue = "An original CLI moved or disappeared. Check its path or skip."
                return
            }
            let job = try SignOutRun(selected)
            current = job
            update()
            Task { [weak self] in
                do {
                    _ = try await NSWorkspace.shared.open([job.script], withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"), configuration: .init())
                    while self?.current?.directory == job.directory && !job.exists("done") {
                        try await Task.sleep(for: .milliseconds(250))
                    }
                    self?.finish(job, stopped: false)
                } catch {
                    self?.finish(job, stopped: true)
                    self?.summary.stringValue = "Couldn’t open Terminal. Copy the commands or skip."
                }
            }
        } catch { summary.stringValue = "Couldn’t prepare Terminal. Copy the commands or skip." }
    }
    private func stopTracking() {
        guard let current else { return }
        finish(current, stopped: true)
        summary.stringValue = "Check Terminal before continuing. A command may still be running."
    }
    private func finish(_ job: SignOutRun, stopped: Bool) {
        guard current?.directory == job.directory else { return }
        current = nil
        stopping = false
        reviewed = true
        for row in rows where row.box.state == .on {
            let ok = job.completed(row.tool)
            let success = row.tool.package == .aws ? "SSO logout succeeded · Keys unchanged" : "Command succeeded"
            row.status.stringValue = ok ? success : "Needs attention"
            row.status.textColor = ok ? .secondaryLabelColor : .systemOrange
            if ok {
                failed.remove(row.tool.package)
                row.box.state = .off
            } else {
                failed.insert(row.tool.package)
            }
        }
        job.clean()
        update()
        if !stopped {
            summary.stringValue = selected.isEmpty ? "Commands finished. Check the results in Terminal." : "Check Terminal. Retry selected commands or continue."
        }
    }
}
