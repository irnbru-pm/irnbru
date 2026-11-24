import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class ScriptsView: NSObject {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private let scripts = NSPopUpButton()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let endorse = NSButton(title: "Add Verified Launcher…", target: nil, action: nil)
    private let revoke = NSButton(title: "Review and Revoke…", target: nil, action: nil)
    private var records: [ScriptBlessingSummary] = []
    private var timer: Timer?
    private var busy = false
    private var loading = false
    private var generation = UUID()
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        scripts.setAccessibilityLabel("Irn Script"); scripts.target = self; scripts.action = #selector(selection)
        details.isSelectable = true; details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        endorse.target = self; endorse.action = #selector(chooseLauncher)
        revoke.target = self; revoke.action = #selector(revokeSelected)
        let instructions = NSTextField(wrappingLabelWithString: "Review an Irn Script with bru bless PATH. Use -e (or --endorse-launcher) to authorize the invoking Verified Launcher for that exact script. Changes require review again.")
        instructions.isSelectable = true
        for item in [ToolLayout.section("Reviewed scripts", [scripts, details, NSStackView(views: [endorse, revoke])]), ToolLayout.disclosure("Command-line setup", [instructions]), message] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        selection()
    }
    func invalidate() {
        generation = UUID()
        busy = false; loading = false
        scripts.removeAllItems(); records.removeAll()
        message.stringValue = ""
        selection()
    }

    private func refresh() {
        guard !busy, !loading, let peer = peer() else { return }; loading = true
        let token = generation
        peer.scriptBlessings { [weak self] data, error in Task { @MainActor [weak self] in
            guard let self, generation == token else { return }; loading = false
            guard let data, data.count <= 4 * 1024 * 1024, let records = try? JSONDecoder().decode([ScriptBlessingSummary].self, from: data) else { message.stringValue = error ?? "Irn Scripts unavailable."; return }
            let previous = scripts.selectedItem?.title
            self.records = records; scripts.removeAllItems(); scripts.addItems(withTitles: records.map(\.path))
            if let previous { scripts.selectItem(withTitle: previous) }
            selection()
        } }
    }
    @objc private func selection() {
        scripts.isHidden = records.isEmpty
        scripts.isEnabled = !busy
        endorse.isHidden = records.isEmpty
        endorse.isEnabled = !busy && records.indices.contains(scripts.indexOfSelectedItem)
        revoke.isHidden = records.isEmpty
        guard records.indices.contains(scripts.indexOfSelectedItem) else { details.stringValue = "No Irn Scripts yet."; revoke.isEnabled = false; return }
        let record = records[scripts.indexOfSelectedItem]
        let capabilities = record.declaration.inherit ? "Inherit execution context" : record.declaration.capabilities.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.title)" }.joined(separator: "\n")
        details.stringValue = "Interpreter: \(record.declaration.interpreter)\nCapabilities: \(capabilities.isEmpty ? "Empty ceiling — later gated operations require Approval" : capabilities)\nSHA256: \(record.digest)\nLauncher Endorsements: \(record.endorsedLaunchers.count)\n" + record.endorsedLaunchers.sorted { $0.key < $1.key }.map { "\($0.key) · \($0.value.rawValue)" }.joined(separator: "\n")
        revoke.isEnabled = !busy
    }
    private struct Endorsement {
        let record: ScriptBlessingSummary
        let launcher: String
        let runtime: LauncherRuntimeRequirement
    }

    @objc private func chooseLauncher() {
        guard !busy, records.indices.contains(scripts.indexOfSelectedItem), let peer = peer() else { return }
        let record = records[scripts.indexOfSelectedItem]
        busy = true; selection()
        let token = generation
        peer.launcherSettings { [weak self] data, error in Task { @MainActor [weak self] in
            guard let self, generation == token else { return }
            busy = false; selection()
            guard let data, let snapshot = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                message.stringValue = error ?? "Verified Launchers unavailable."; return
            }
            let menu = NSMenu()
            menu.autoenablesItems = false
            for (id, name) in snapshot.launcherNames.sorted(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
                let runtimes = snapshot.scriptRuntimes(for: id)
                for runtime in runtimes {
                    var title = name
                    if runtimes.count > 1 {
                        title += runtime == .hardened ? " (library validation enabled)" : " (library validation disabled)"
                    }
                    let item = menu.addItem(withTitle: title, action: #selector(endorseSelected(_:)), keyEquivalent: "")
                    item.target = self; item.toolTip = id
                    item.representedObject = Endorsement(record: record, launcher: id, runtime: runtime)
                    if record.endorsedLaunchers[id] == runtime { item.state = .on; item.isEnabled = false }
                }
            }
            guard !menu.items.isEmpty else {
                message.stringValue = "Add a launcher on the Verified Launchers page first."; return
            }
            guard records.indices.contains(scripts.indexOfSelectedItem), records[scripts.indexOfSelectedItem].revision == record.revision,
                  view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: endorse.bounds.minY), in: endorse)
        } }
    }

    @objc private func endorseSelected(_ sender: NSMenuItem) {
        guard !busy, let choice = sender.representedObject as? Endorsement, let peer = peer() else { return }
        busy = true; selection()
        let token = generation
        peer.endorseScript(choice.record.path, revision: choice.record.revision.uuidString, launcher: choice.launcher,
                           runtime: choice.runtime.rawValue) { [weak self] error in Task { @MainActor [weak self] in
            guard let self, generation == token else { return }
            busy = false; selection()
            message.stringValue = error ?? "Launcher endorsed."
            refresh()
        } }
    }
    @objc private func revokeSelected() {
        guard !busy, records.indices.contains(scripts.indexOfSelectedItem), let peer = peer() else { return }
        let record = records[scripts.indexOfSelectedItem]; busy = true; selection()
        let token = generation
        peer.revokeScript(record.path, revision: record.revision.uuidString) { [weak self] error in Task { @MainActor [weak self] in
            guard let self, generation == token else { return }; busy = false; message.stringValue = error ?? "Blessing revoked."; refresh()
        } }
    }
}
