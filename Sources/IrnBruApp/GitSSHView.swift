import AppKit
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI

@MainActor final class GitSSHView: NSObject {
    let view = NSStackView()
    private let transportSwitch = NSSwitch()
    private var configuration: SSHAgentConfiguration?
    var reloadAgent: (() -> Void)?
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
        let instructions = NSTextField(wrappingLabelWithString: "Use the IrnBru SSH transport for Apple Git across all repositories and new clones. It requires a known host key and opens a fresh connection for each operation.")
        transportSwitch.setAccessibilityLabel("Use git + ssh for all repositories")
        transportSwitch.isEnabled = false
        transportSwitch.target = self
        transportSwitch.action = #selector(toggleTransport)
        let note = NSTextField(wrappingLabelWithString: "The selected SSH key’s approval policy also applies. Push access includes force-push and deletion where the server permits them.")
        view.addArrangedSubview(ToolLayout.section("Use git + ssh for all repositories", [instructions], accessory: transportSwitch))
        view.addArrangedSubview(ToolLayout.section("Verified Launchers", [note, list, status]))
    }

    func update(_ configuration: SSHAgentConfiguration) {
        self.configuration = configuration
        transportSwitch.state = configuration.gitSSHEnabled ? .on : .off
        transportSwitch.isEnabled = configuration.enabled && !changingTransport
    }

    private var changingTransport = false
    @objc private func toggleTransport() {
        guard let configuration, let service = peer(), !changingTransport else { return }
        let edit = SSHAgentEdit(generation: configuration.generation, action: transportSwitch.state == .on ? "enableGitSSH" : "disableGitSSH")
        guard let data = try? JSONEncoder().encode(edit) else { return }
        changingTransport = true
        transportSwitch.isEnabled = false
        service.changeSSH(data) { [weak self] error in Task { @MainActor in
            guard let self else { return }
            self.changingTransport = false
            self.status.stringValue = error ?? ""
            self.reloadAgent?()
        } }
    }

    func invalidate() {
        request = UUID()
        configuration = nil
        changingTransport = false
        transportSwitch.isEnabled = false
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
                self.snapshot = nil
                self.clearRows()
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
