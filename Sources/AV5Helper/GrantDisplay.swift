import AppKit
import AV5Authorization

@MainActor final class GrantDisplay: NSObject {
    private var panel: NSPanel?
    private var rows: [UUID: (NSStackView, NSTextField, NSButton)] = [:]
    private let stack = NSStackView()
    var action: (UUID, String) -> Void = { _, _ in }

    func update(_ grants: [GrantSummary]) {
        guard !grants.isEmpty else {
            panel?.orderOut(nil)
            for row in rows.values { stack.removeArrangedSubview(row.0); row.0.removeFromSuperview() }
            rows.removeAll(); return
        }
        if panel == nil {
            let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1000, height: 700)
            let panel = NSPanel(contentRect: NSRect(x: screen.minX + 20, y: screen.minY + 20, width: 540, height: 120), styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Automic Vault · Temporary Write Access"
            panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.level = .floating
            stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
            stack.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView!.addSubview(stack)
            NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 12), stack.trailingAnchor.constraint(equalTo: panel.contentView!.trailingAnchor, constant: -12), stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 10)])
            self.panel = panel
        }
        for id in Array(rows.keys) where !grants.contains(where: { $0.id == id }) {
            let row = rows.removeValue(forKey: id)!.0; stack.removeArrangedSubview(row); row.removeFromSuperview()
        }
        for grant in grants {
            if rows[grant.id] == nil {
                let label = NSTextField(wrappingLabelWithString: "")
                let pause = button("Pause", id: grant.id, action: "pause")
                let row = NSStackView(views: [label, NSStackView(views: [button("+10 minutes", id: grant.id, action: "extend"), pause, button("End", id: grant.id, action: "end")])])
                row.orientation = .vertical; row.alignment = .leading
                stack.addArrangedSubview(row); rows[grant.id] = (row, label, pause)
            }
            let row = rows[grant.id]!
            row.1.stringValue = "\(grant.name) · \(grant.task) · \(Int(grant.remaining))s\(grant.suspended ? " · Paused" : "")"
            row.2.title = grant.suspended ? "Resume" : "Pause"
            row.2.identifier = NSUserInterfaceItemIdentifier(grant.id.uuidString + ":" + (grant.suspended ? "resume" : "pause"))
        }
        panel?.setContentSize(NSSize(width: 540, height: max(85, grants.count * 80 + 20)))
        if panel?.isVisible == false { panel?.orderFrontRegardless() }
    }
    private func button(_ title: String, id: UUID, action: String) -> NSButton {
        let button = NSButton(title: title, target: self, action: #selector(controlGrant(_:)))
        button.identifier = NSUserInterfaceItemIdentifier(id.uuidString + ":" + action)
        return button
    }
    @objc private func controlGrant(_ sender: NSButton) {
        let parts = sender.identifier!.rawValue.split(separator: ":").map(String.init)
        if let id = UUID(uuidString: parts[0]) { action(id, parts[1]) }
    }
}
