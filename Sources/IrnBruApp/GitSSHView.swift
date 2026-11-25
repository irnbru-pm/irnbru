import AppKit
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI

@MainActor final class GitSSHView: NSObject {
    let view = NSStackView()
    private let list = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "")
    private let peer: () -> EngineService?
    private var snapshot: LauncherSettingsSnapshot?
    private var saving = false
    private var request = UUID()

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        view.orientation = .vertical
        list.orientation = .vertical
        for stack in [view, list] { stack.alignment = .leading }
        let instructions = NSTextField(wrappingLabelWithString: "Choose a Git repository to set its local SSH command. Apple Git will use a fresh connection to the server’s hostname and verify its known host key. SSH config aliases are unavailable.")
        let setup = NSButton(title: "Configure Repository…", target: self, action: #selector(configureRepository))
        let command = NSTextField(wrappingLabelWithString: "/usr/bin/git clone -c core.sshCommand='" + GitSSHOperation.sshCommand + "' <ssh-url>")
        command.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        command.isSelectable = true
        let note = NSTextField(wrappingLabelWithString: "The selected SSH key’s approval policy also applies. Push access includes force-push and deletion where the server permits them.")
        view.addArrangedSubview(ToolLayout.section("Apple Git transport", [instructions, setup, ToolLayout.disclosure("Clone a new repository", [command])]))
        view.addArrangedSubview(ToolLayout.section("Verified Launchers", [note, list, status]))
    }

    @objc private func configureRepository() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Set SSH Command"
        panel.message = "Choose a repository. This replaces its local core.sshCommand setting."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let directory = panel.url, self.view.window != nil else { return }
            Task {
                let result = await Task.detached {
                    let git = Process()
                    git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
                    git.arguments = ["-C", directory.path, "config", "--local", "core.sshCommand", GitSSHOperation.sshCommand]
                    git.environment = ["PATH": "/usr/bin:/bin", "GIT_CEILING_DIRECTORIES": directory.deletingLastPathComponent().path]
                    git.standardInput = FileHandle.nullDevice
                    git.standardError = FileHandle.nullDevice
                    do {
                        try git.run()
                        git.waitUntilExit()
                        return git.terminationStatus == 0 ? "Configured " + directory.lastPathComponent + "." : "Could not configure this repository. Choose its root directory and check write access."
                    } catch { return error.localizedDescription }
                }.value
                self.status.stringValue = result
            }
        }
    }

    func invalidate() {
        request = UUID()
        snapshot = nil
        saving = false
        clearRows()
    }

    private func clearRows() {
        for row in list.arrangedSubviews { row.removeFromSuperview() }
    }

    func refresh() {
        guard !saving, let service = peer() else { return }
        let token = UUID()
        request = token
        service.launcherSettings { [weak self] data, error in Task { @MainActor in
            guard let self, self.request == token else { return }
            guard let data, let state = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                self.invalidate()
                self.status.stringValue = error ?? "Launcher settings unavailable."
                return
            }
            self.snapshot = state
            self.clearRows()
            let names = state.launcherNames
            for id in names.keys.sorted(by: { (names[$0]!, $0) < (names[$1]!, $1) }) {
                let name = names[id]!
                let picker = NSPopUpButton()
                picker.identifier = .init(id)
                picker.addItems(withTitles: GitSSHAccess.allCases.map(\.title))
                picker.selectItem(withTitle: (state.settings.launchers[id]?.gitSSHAccess ?? .deny).title)
                picker.setAccessibilityLabel("Git access for " + name)
                picker.target = self
                picker.action = #selector(self.change(_:))
                let row = NSStackView(views: [launcherIdentityColumn(id, displayName: name).0, picker])
                self.list.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: self.list.widthAnchor).isActive = true
            }
            if names.isEmpty { self.status.stringValue = "Add a Verified Launcher to configure Git access." }
        } }
    }

    @objc private func change(_ sender: NSPopUpButton) {
        guard !saving, let state = snapshot, let id = sender.identifier?.rawValue,
              let name = state.launcherNames[id], let service = peer(),
              GitSSHAccess.allCases.indices.contains(sender.indexOfSelectedItem) else { return }
        let access = GitSSHAccess.allCases[sender.indexOfSelectedItem]
        var next = state.settings
        var prefs = next.launchers[id] ?? LauncherPreferences(name: name, path: "")
        if next.launchers[id] == nil { prefs.listedTools = [] }
        prefs.gitSSHAccess = access == .deny ? nil : access
        next.launchers[id] = prefs
        guard let data = try? JSONEncoder().encode(next) else { return }
        saving = true
        let token = UUID()
        request = token
        for row in list.arrangedSubviews { (row.subviews.last as? NSPopUpButton)?.isEnabled = false }
        status.stringValue = "Saving…"
        service.setLauncherSettings(data) { [weak self] error in Task { @MainActor in
            guard let self, self.request == token else { return }
            self.saving = false
            self.status.stringValue = error ?? ""
            self.refresh()
        } }
    }
}
