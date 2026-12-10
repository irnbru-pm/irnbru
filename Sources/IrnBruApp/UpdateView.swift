import AppKit
import IrnBruCore
import IrnBruInstallation

@MainActor final class UpdateView: NSObject {
    let view = NSStackView()
    private let tool: String
    private let name: String
    let status = SetupStatusField(wrappingLabelWithString: "Check the app's reviewed tool catalog for updates.")
    private let update = NSButton(title: "Update", target: nil, action: nil)
    private let check = NSButton(title: "Check for Updates", target: nil, action: nil)
    let defaultAuto = NSButton(checkboxWithTitle: "Automatically update tools by default", target: nil, action: nil)
    private let toolAuto = NSPopUpButton()
    private var snapshot: UpdateSnapshot?
    private var busy = false
    private var request = UUID()
    private let peer: () -> EngineService?
    init(tool: String = "gh", compact: Bool = false, peer: @escaping () -> EngineService?) {
        self.tool = tool; name = tool == "gh" ? "GitHub CLI" : "AWS CLI"
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 8
        update.target = self; update.action = #selector(apply); update.isEnabled = false
        check.target = self; check.action = #selector(refresh)
        defaultAuto.target = self; defaultAuto.action = #selector(configure)
        toolAuto.addItems(withTitles: ["Use default", "Automatic updates off", "Automatic minor/patch updates on"])
        toolAuto.target = self; toolAuto.action = #selector(configure)
        toolAuto.setAccessibilityLabel("\(name) automatic updates")
        let note = NSTextField(wrappingLabelWithString: "Major upgrades always need your approval.")
        note.textColor = .secondaryLabelColor
        if compact { check.title = "Refresh"; update.title = "Install AWS CLI"; status.stringValue = "Connect to the helper to check installation." }
        let controls: [NSView] = compact ? [status, NSStackView(views: [update, check])] : [status, NSStackView(views: [check, update]), defaultAuto, NSStackView(views: [NSTextField(labelWithString: "Automatic updates:"), toolAuto]), note]
        for item in controls { view.addArrangedSubview(item) }
        defaultAuto.isEnabled = false; toolAuto.isEnabled = false
        defaultAuto.isHidden = tool != "gh"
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
        peer.toolUpdateState(tool) { [weak self] data, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false; self.check.isEnabled = true
                guard let data, data.count <= 16384, let snapshot = try? JSONDecoder().decode(UpdateSnapshot.self, from: data) else {
                    self.status.reportError(failure ?? "Update state unavailable. Enable or update the installer.")
                    self.defaultAuto.isEnabled = false; self.toolAuto.isEnabled = false; return
                }
                self.snapshot = snapshot
                let state = snapshot.installation
                let package = ManagedPackage(rawValue: self.tool)
                let availableVersion = package?.displayVersion(state.candidate.version) ?? state.candidate.version
                if let installed = state.installed {
                    let installedVersion = package?.displayVersion(installed.version) ?? installed.version
                    self.status.stringValue = state.updateAvailable ? "Available: \(availableVersion) · Installed: \(installedVersion)" : "Version \(installedVersion) · Up to date"
                } else {
                    self.status.stringValue = "\(self.name) is not installed."
                }
                self.update.title = state.updateAvailable && state.installed?.version == state.candidate.version ? "Update Packaged Integration" : state.installed == nil && self.tool == "aws" ? "Install AWS CLI" : "Update to \(availableVersion)"
                self.update.isHidden = !state.updateAvailable && state.installed != nil
                self.update.isEnabled = state.updateAvailable || (self.tool == "aws" && state.installed == nil)
                self.defaultAuto.state = snapshot.preferences.automaticDefault ? .on : .off
                self.toolAuto.selectItem(at: (self.tool == "aws" ? snapshot.preferences.awsOverride : snapshot.preferences.ghOverride).map { $0 ? 2 : 1 } ?? 0)
                self.defaultAuto.isEnabled = true; self.toolAuto.isEnabled = true
            }
        }
    }
    @objc private func apply() {
        guard !busy, let snapshot, let peer = peer() else { return }
        let id = UUID(); request = id
        busy = true; update.isEnabled = false
        status.stringValue = "Downloading and verifying \(name)…"
        peer.publishTool(tool, candidate: snapshot.installation.candidate.digest, replacing: snapshot.installation.installed?.digest ?? "") { [weak self] result, failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false
                if let failure { self.status.reportError(failure); self.check.isEnabled = true }
                else { self.refresh() }
            }
        }
    }
    @objc private func configure() {
        guard !busy, let snapshot, let peer = peer() else { return }
        let override: Bool? = toolAuto.indexOfSelectedItem == 0 ? nil : toolAuto.indexOfSelectedItem == 2
        let next = UpdatePreferences(automaticDefault: tool == "gh" ? defaultAuto.state == .on : snapshot.preferences.automaticDefault, ghOverride: tool == "gh" ? override : snapshot.preferences.ghOverride, awsOverride: tool == "aws" ? override : snapshot.preferences.awsOverride)
        guard let data = try? JSONEncoder().encode(next) else { return }
        let id = UUID(); request = id
        busy = true; defaultAuto.isEnabled = false; toolAuto.isEnabled = false
        peer.configureUpdates(data, expected: snapshot.preferences.revision.uuidString) { [weak self] failure in
            Task { @MainActor in
                guard let self, self.request == id else { return }; self.busy = false
                if let failure {
                    self.status.reportError(failure)
                    self.defaultAuto.state = snapshot.preferences.automaticDefault ? .on : .off
                    self.toolAuto.selectItem(at: (self.tool == "aws" ? snapshot.preferences.awsOverride : snapshot.preferences.ghOverride).map { $0 ? 2 : 1 } ?? 0)
                    self.defaultAuto.isEnabled = true; self.toolAuto.isEnabled = true
                } else { self.refresh() }
            }
        }
    }
}
