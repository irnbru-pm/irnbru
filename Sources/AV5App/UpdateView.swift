import AppKit
import AV5Core
import AV5Installation

@MainActor final class UpdateView: NSObject {
    let view = NSStackView()
    private let status = NSTextField(wrappingLabelWithString: "Check the app's reviewed tool catalog for updates.")
    private let update = NSButton(title: "Update", target: nil, action: nil)
    private let check = NSButton(title: "Check for Updates", target: nil, action: nil)
    private let defaultAuto = NSButton(checkboxWithTitle: "Automatically update tools by default", target: nil, action: nil)
    private let toolAuto = NSPopUpButton()
    private var snapshot: UpdateSnapshot?
    private var busy = false
    private var request = UUID()
    private let peer: () -> EngineService?
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        update.target = self; update.action = #selector(apply); update.isEnabled = false
        check.target = self; check.action = #selector(refresh)
        defaultAuto.target = self; defaultAuto.action = #selector(configure)
        toolAuto.addItems(withTitles: ["Use default", "Automatic updates off", "Automatic minor/patch updates on"])
        toolAuto.target = self; toolAuto.action = #selector(configure)
        toolAuto.setAccessibilityLabel("GitHub CLI automatic updates")
        let note = NSTextField(wrappingLabelWithString: "Major upgrades always require Update. Checks need no approval. Existing generations are retained.")
        note.textColor = .secondaryLabelColor
        for item in [status, NSStackView(views: [check, update]), defaultAuto, NSStackView(views: [NSTextField(labelWithString: "GitHub CLI:"), toolAuto]), note] { view.addArrangedSubview(item) }
        defaultAuto.isEnabled = false; toolAuto.isEnabled = false
    }
    func invalidate() {
        request = UUID(); busy = false; snapshot = nil
        check.isEnabled = false; update.isEnabled = false
        defaultAuto.isEnabled = false; toolAuto.isEnabled = false
        status.stringValue = "Reconnect to the helper to manage updates."
    }
    @objc func refresh() {
        guard !busy, let peer = peer() else { return }
        let id = UUID(); request = id
        busy = true; check.isEnabled = false; update.isEnabled = false
        peer.updateState { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false; self.check.isEnabled = true
                guard let data, data.count <= 16384, let snapshot = try? JSONDecoder().decode(UpdateSnapshot.self, from: data) else {
                    self.status.stringValue = failure ?? "Update state unavailable. Enable or update the installer."
                    self.defaultAuto.isEnabled = false; self.toolAuto.isEnabled = false; return
                }
                self.snapshot = snapshot
                let state = snapshot.installation
                self.status.stringValue = state.installed == nil ? "Install GitHub CLI before updating it." : state.updateAvailable ? "Available: \(state.candidate.version) · Installed: \(state.installed!.version)" : "GitHub CLI is up to date with this app's reviewed catalog (\(state.candidate.version))."
                self.update.title = "Update to \(state.candidate.version)"
                self.update.isEnabled = state.updateAvailable
                self.defaultAuto.state = snapshot.preferences.automaticDefault ? .on : .off
                self.toolAuto.selectItem(at: snapshot.preferences.ghOverride.map { $0 ? 2 : 1 } ?? 0)
                self.defaultAuto.isEnabled = true; self.toolAuto.isEnabled = true
            }
        }
    }
    @objc private func apply() {
        guard !busy, let snapshot, let installed = snapshot.installation.installed, let peer = peer() else { return }
        let id = UUID(); request = id
        busy = true; update.isEnabled = false
        status.stringValue = "Preparing verified generation…"
        peer.updateGH(candidate: snapshot.installation.candidate.digest, replacing: installed.digest) { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false
                if let failure { self.status.stringValue = failure; self.check.isEnabled = true }
                else { self.refresh() }
            }
        }
    }
    @objc private func configure() {
        guard !busy, let snapshot, let peer = peer() else { return }
        let override: Bool? = toolAuto.indexOfSelectedItem == 0 ? nil : toolAuto.indexOfSelectedItem == 2
        let next = UpdatePreferences(automaticDefault: defaultAuto.state == .on, ghOverride: override)
        guard let data = try? JSONEncoder().encode(next) else { return }
        let id = UUID(); request = id
        busy = true; defaultAuto.isEnabled = false; toolAuto.isEnabled = false
        peer.configureUpdates(data, expected: snapshot.preferences.revision.uuidString) { [weak self] failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false
                if let failure {
                    self.status.stringValue = failure
                    self.defaultAuto.state = snapshot.preferences.automaticDefault ? .on : .off
                    self.toolAuto.selectItem(at: snapshot.preferences.ghOverride.map { $0 ? 2 : 1 } ?? 0)
                    self.defaultAuto.isEnabled = true; self.toolAuto.isEnabled = true
                } else { self.refresh() }
            }
        }
    }
}
