import AppKit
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

    var guidance: (arguments: String?, detail: String) {
        switch package {
        case .gh: ("auth logout", "gh 2.106+ revokes recognized CLI OAuth tokens, affecting copies. Revoke personal tokens in GitHub Settings.")
        case .aws: ("sso logout", "Clears cached SSO sessions across all profiles. Rotate or deactivate long-lived access keys in IAM.")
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
    let run = NSButton(title: "Run in Terminal", target: nil, action: nil)
    private let summary = NSTextField(wrappingLabelWithString: "")
    private var rows: [(tool: SignOutTool, box: NSButton, status: NSTextField)] = []
    private var current: SignOutRun?
    var changed: () -> Void = {}
    var busy: Bool { current != nil }
    var reviewed = false
    var selected: [SignOutTool] { rows.filter { $0.box.state == .on }.map(\.tool) }
    var preview: String { selected.compactMap(\.command).joined(separator: "\n") }

    init(tools: [SignOutTool], migrating: Bool = true) {
        self.tools = tools
        super.init()
        views.orientation = .vertical
        views.alignment = .leading
        views.spacing = 10
        func add(_ view: NSView) {
            views.addArrangedSubview(view)
            view.widthAnchor.constraint(equalTo: views.widthAnchor).isActive = true
        }
        func label(_ text: String) -> NSTextField {
            let field = NSTextField(wrappingLabelWithString: text)
            field.textColor = .secondaryLabelColor
            field.font = .systemFont(ofSize: 12)
            field.preferredMaxLayoutWidth = 425
            field.setContentCompressionResistancePriority(.required, for: .vertical)
            return field
        }
        add(NSTextField(wrappingLabelWithString: migrating
            ? "Choose which tools to sign out of before installation. Skip to migrate without signing out."
            : "Choose which original tools to sign out of. Return to migration when you’re done."))
        for tool in tools {
            let box = NSButton(checkboxWithTitle: tool.package.name, target: self, action: #selector(update))
            box.font = .systemFont(ofSize: 13, weight: .semibold)
            let status = label(tool.command != nil ? "" : tool.executable == nil ? "Original CLI not found" : "Manual steps")
            let heading = NSStackView(views: [box, NSView(), status])
            let card = NSBox()
            card.boxType = .custom
            card.cornerRadius = 10
            card.borderWidth = 1
            card.borderColor = .separatorColor
            card.fillColor = .controlBackgroundColor
            let body = NSStackView()
            body.orientation = .vertical
            body.alignment = .leading
            body.spacing = 5
            body.edgeInsets = NSEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
            func line(_ item: NSView) {
                body.addArrangedSubview(item)
                item.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -24).isActive = true
            }
            line(heading)
            if let command = tool.command {
                let code = label(command)
                code.lineBreakMode = .byCharWrapping
                code.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
                code.textColor = .labelColor
                code.isSelectable = true
                line(code)
            }
            line(label(tool.guidance.detail))
            if tool.package == .aws {
                let link = NSButton(title: "Manage access keys in IAM ↗", target: self, action: #selector(iam))
                link.isBordered = false
                link.contentTintColor = .linkColor
                link.controlSize = .small
                body.addArrangedSubview(link)
            }
            card.contentViewMargins = .zero
            card.contentView = body
            add(card)
            rows.append((tool, box, status))
        }
        add(label("Check the provider for revocation, even if the command succeeds. After migration, sign in again with each IrnBru CLI."))
        summary.font = .systemFont(ofSize: 12, weight: .medium)
        add(summary)
        copy.target = self; copy.action = #selector(copyCommands)
        run.target = self; run.action = #selector(launch)
        update()
    }

    @objc private func iam() {
        NSWorkspace.shared.open(URL(string: "https://console.aws.amazon.com/iam/home#/security_credentials")!)
    }
    @objc private func update() {
        for row in rows {
            row.box.isEnabled = !busy && row.tool.command != nil
            row.box.setAccessibilityHelp(row.status.stringValue + " " + row.tool.guidance.detail)
        }
        copy.isEnabled = !busy && !selected.isEmpty
        run.isEnabled = busy || !selected.isEmpty
        run.title = busy ? "Stop Remaining" : "Run in Terminal"
        summary.stringValue = busy ? "Finish the prompts in Terminal before continuing." : "\(selected.count) of \(tools.count) selected"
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
    @objc private func launch() {
        if let current {
            do {
                try current.stop()
                if current.exists("started") && !current.exists("done") {
                    summary.stringValue = "Finish or cancel the active command in Terminal."
                    run.title = "Stop Tracking"
                    run.action = #selector(stopTracking)
                } else { finish(current, stopped: true) }
            } catch { summary.stringValue = "Couldn’t stop the queue. Check Terminal." }
            return
        }
        guard !selected.isEmpty else { return }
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
    @objc private func stopTracking() {
        guard let current else { return }
        finish(current, stopped: true)
        summary.stringValue = "Check Terminal before continuing. A command may still be running."
    }
    private func finish(_ job: SignOutRun, stopped: Bool) {
        guard current?.directory == job.directory else { return }
        current = nil
        run.action = #selector(launch)
        reviewed = true
        for row in rows where row.box.state == .on {
            let ok = job.completed(row.tool)
            row.status.stringValue = ok ? "Command succeeded" : "Needs attention"
            row.status.textColor = ok ? .secondaryLabelColor : .systemOrange
            if ok { row.box.state = .off }
        }
        job.clean()
        update()
        if !stopped {
            summary.stringValue = selected.isEmpty ? "Commands finished. Check the results in Terminal." : "Check Terminal. Retry selected commands or continue."
        }
    }
}
