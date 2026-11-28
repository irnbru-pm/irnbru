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
        let note = NSTextField(wrappingLabelWithString: "A matching blessed script grant authorizes the selected SSH key for that Git operation. Explicit denials still apply. Push access includes force-push and deletion where the server permits them.")
        view.addArrangedSubview(ToolLayout.section("Verified Launchers", [note, list, status]))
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
                self.snapshot = nil
                self.clearRows()
                self.status.stringValue = error ?? "Launcher settings unavailable."
                return
            }
            self.snapshot = state
            self.clearRows()
            let names = state.launcherNames.map { (id: $0.key, name: launcherDisplayName($0.key, saved: $0.value)) }
            for (id, name) in names.sorted(by: { ($0.name, $0.id) < ($1.name, $1.id) }) {
                let picker = NSPopUpButton()
                picker.identifier = .init(id)
                picker.addItems(withTitles: GitSSHAccess.allCases.map(\.title))
                picker.selectItem(withTitle: (state.settings.launchers[id]?.gitSSHAccess ?? .approvalRequired).title)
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
        prefs.gitSSHAccess = access == .approvalRequired ? nil : access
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
