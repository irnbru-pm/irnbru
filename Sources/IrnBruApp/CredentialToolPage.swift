import AppKit
import SwiftUI

@MainActor final class CredentialToolPage: NSStackView {
    private let tabs = NSSegmentedControl(labels: ["Credentials", "Execution Control"], trackingMode: .selectOne, target: nil, action: nil)
    private let credentialContent: NSStackView
    private let executionContent: NSView
    private let homepage: URL
    private let source: URL

    init(title: String, homepage: String, source: String, protections: [String], credentials: [NSView], execution: NSView, installation: [NSView]) {
        self.homepage = URL(string: homepage)!
        self.source = URL(string: source)!
        credentialContent = NSStackView(views: credentials)
        executionContent = execution
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 24

        let heading = NSTextField(labelWithString: title)
        heading.font = .systemFont(ofSize: 26, weight: .bold)
        let home = NSButton(image: NSImage(systemSymbolName: "globe", accessibilityDescription: "Homepage")!, target: self, action: #selector(openHomepage))
        let code = NSButton(image: NSImage(systemSymbolName: "chevron.left.forwardslash.chevron.right", accessibilityDescription: "Source on GitHub")!, target: self, action: #selector(openSource))
        home.bezelStyle = .accessoryBarAction; code.bezelStyle = .accessoryBarAction
        let preview = NSHostingView(rootView: OpenGraphPreview(homepage: self.homepage, fallback: self.source))
        preview.sizingOptions = []
        let header = NSView()
        for item in [heading, preview, home, code] {
            item.translatesAutoresizingMaskIntoConstraints = false
            header.addSubview(item)
        }
        addArrangedSubview(header)
        NSLayoutConstraint.activate([
            header.widthAnchor.constraint(equalTo: widthAnchor),
            heading.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            heading.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            preview.topAnchor.constraint(equalTo: header.topAnchor),
            preview.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            preview.widthAnchor.constraint(equalToConstant: 240),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 1 / OpenGraphPreview.aspectRatio),
            preview.trailingAnchor.constraint(equalTo: home.leadingAnchor, constant: -16),
            code.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            code.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            home.trailingAnchor.constraint(equalTo: code.leadingAnchor, constant: -8),
            home.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: preview.leadingAnchor, constant: -16),
        ])
        let summary = ToolLayout.section("How IrnBru protects this tool", protections.map { NSTextField(wrappingLabelWithString: "•  \($0)") })
        summary.layer?.borderWidth = 1
        summary.layer?.borderColor = NSColor.gray.withAlphaComponent(0.25).cgColor
        addArrangedSubview(summary)
        tabs.target = self; tabs.action = #selector(selectTab)
        tabs.selectedSegment = 0
        tabs.setAccessibilityLabel("Tool settings")
        addArrangedSubview(tabs)
        credentialContent.orientation = .vertical; credentialContent.alignment = .leading; credentialContent.spacing = 16
        addArrangedSubview(credentialContent)
        addArrangedSubview(executionContent)
        addArrangedSubview(ToolLayout.disclosure("Installation & Updates", installation))
        selectTab()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func selectTab() {
        credentialContent.isHidden = tabs.selectedSegment != 0
        executionContent.isHidden = tabs.selectedSegment != 1
    }
    @objc private func openHomepage() { NSWorkspace.shared.open(homepage) }
    @objc private func openSource() { NSWorkspace.shared.open(source) }
}
