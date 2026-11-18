import AppKit
import IrnBruCore
import IrnBruAuthorization

@MainActor final class ScriptsView: NSObject {
    let view = NSStackView()
    private let peer: () -> EngineService?
    private let scripts = NSPopUpButton()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let revoke = NSButton(title: "Review and Revoke…", target: nil, action: nil)
    private var records: [ScriptBlessingSummary] = []
    private var timer: Timer?
    private var busy = false
    private var loading = false
    init(peer: @escaping () -> EngineService?) {
        self.peer = peer; super.init()
        view.orientation = .vertical; view.alignment = .leading; view.spacing = 12
        scripts.setAccessibilityLabel("Irn Script"); scripts.target = self; scripts.action = #selector(selection)
        details.isSelectable = true; details.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        revoke.target = self; revoke.action = #selector(revokeSelected)
        let cli = Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/IrnBru Helper.app/Contents/MacOS/av").path
        let instructions = NSTextField(wrappingLabelWithString: "Review an Irn Script with av bless PATH. Use -e (or --endorse-launcher) to authorize the invoking Verified Launcher for that exact script. Changes require review again.\n\nScript CLI: \(cli)")
        instructions.isSelectable = true
        for item in [ToolLayout.section("Reviewed scripts", [scripts, details, revoke]), ToolLayout.disclosure("Command-line setup", [instructions]), message] { view.addArrangedSubview(item) }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        selection()
    }
    private func refresh() {
        guard !busy, !loading, let peer = peer() else { return }; loading = true
        peer.scriptBlessings { [weak self] data, error in Task { @MainActor [weak self] in
            guard let self else { return }; loading = false
            guard let data, data.count <= 4 * 1024 * 1024, let records = try? JSONDecoder().decode([ScriptBlessingSummary].self, from: data) else { message.stringValue = error ?? "Irn Scripts unavailable."; return }
            let previous = scripts.selectedItem?.title
            self.records = records; scripts.removeAllItems(); scripts.addItems(withTitles: records.map(\.path))
            if let previous { scripts.selectItem(withTitle: previous) }
            selection()
        } }
    }
    @objc private func selection() {
        scripts.isHidden = records.isEmpty
        revoke.isHidden = records.isEmpty
        guard records.indices.contains(scripts.indexOfSelectedItem) else { details.stringValue = "No Irn Scripts yet."; revoke.isEnabled = false; return }
        let record = records[scripts.indexOfSelectedItem]
        let capabilities = record.declaration.inherit ? "Inherit execution context" : record.declaration.capabilities.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value.title)" }.joined(separator: "\n")
        details.stringValue = "Interpreter: \(record.declaration.interpreter)\nCapabilities: \(capabilities.isEmpty ? "Empty ceiling — later gated operations require Approval" : capabilities)\nSHA256: \(record.digest)\nLauncher Endorsements: \(record.endorsedLaunchers.count)\n" + record.endorsedLaunchers.sorted { $0.key < $1.key }.map { "\($0.key) · \($0.value.rawValue)" }.joined(separator: "\n")
        revoke.isEnabled = !busy
    }
    @objc private func revokeSelected() {
        guard !busy, records.indices.contains(scripts.indexOfSelectedItem), let peer = peer() else { return }
        let record = records[scripts.indexOfSelectedItem]; busy = true; selection()
        peer.revokeScript(record.path, revision: record.revision.uuidString) { [weak self] error in Task { @MainActor [weak self] in
            guard let self else { return }; busy = false; message.stringValue = error ?? "Blessing revoked."; refresh()
        } }
    }
}
