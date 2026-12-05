import AppKit
import IrnBruAuthorization

@MainActor final class CredentialExposureView: NSObject {
    static let title = "Exposed Credentials"
    let view = NSScrollView()
    private let rows = NSStackView()
    var refresh: (() -> Void)?

    override init() {
        super.init()
        let message = NSTextField(wrappingLabelWithString: "Other processes running as you can read credentials at these locations.")
        message.textColor = .secondaryLabelColor
        let button = NSButton(title: "Check Again", target: self, action: #selector(checkAgain))
        let stack = NSStackView(views: [message, button, rows])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 16
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let document = NSView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        view.documentView = document
        view.hasVerticalScroller = true
        view.drawsBackground = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: view.contentView.widthAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -28),
            stack.topAnchor.constraint(equalTo: document.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -28)
        ])
        ToolNavigation.fitContents(stack)
    }

    @objc private func checkAgain() { refresh?() }

    func show(_ findings: [CredentialExposure]) {
        for row in rows.arrangedSubviews { row.removeFromSuperview() }
        let groups = Dictionary(grouping: findings) { $0.tool.title }
        for tool in groups.keys.sorted() {
            let title = NSTextField(labelWithString: tool)
            title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
            let locations = NSTextField(wrappingLabelWithString: groups[tool, default: []].map(\.location).joined(separator: "\n"))
            locations.isSelectable = true
            let group = NSStackView(views: [title, locations])
            group.orientation = .vertical
            group.alignment = .leading
            group.spacing = 4
            rows.addArrangedSubview(group)
            group.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
            ToolNavigation.fitContents(group)
        }
    }
}
