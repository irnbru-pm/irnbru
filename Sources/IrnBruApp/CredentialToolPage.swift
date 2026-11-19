import AppKit
import SwiftUI

@MainActor final class CredentialToolPage: NSStackView {
    private let tabs = NSSegmentedControl(labels: ["Credentials", "Execution Control"], trackingMode: .selectOne, target: nil, action: nil)
    private let credentialContent: NSStackView
    private let executionContent: NSView
    private let homepage: URL
    private let source: URL
    private(set) lazy var toolbarItems = [
        toolbarItem("ToolHomepage", title: "Homepage", symbol: "globe", action: #selector(openHomepage)),
        toolbarItem("ToolSource", title: "Source on GitHub", symbol: "chevron.left.forwardslash.chevron.right", action: #selector(openSource)),
    ]

    init(homepage: String, source: String, protections: [String], credentials: [NSView], execution: NSView, installation: [NSView]) {
        self.homepage = URL(string: homepage)!
        self.source = URL(string: source)!
        credentialContent = NSStackView(views: credentials)
        executionContent = execution
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 24

        let preview = NSHostingView(rootView: OpenGraphPreview(homepage: self.homepage, fallback: self.source))
        preview.sizingOptions = []
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 240),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 1 / OpenGraphPreview.aspectRatio),
        ])
        addArrangedSubview(ToolLayout.section("How IrnBru protects this tool",
            protections.map { NSTextField(wrappingLabelWithString: "•  \($0)") }, accessory: preview))
        tabs.target = self; tabs.action = #selector(selectTab)
        tabs.selectedSegment = 0
        tabs.setAccessibilityLabel("Tool settings")
        credentialContent.orientation = .vertical; credentialContent.alignment = .leading; credentialContent.spacing = 16
        addArrangedSubview(ToolLayout.card([
            tabs, credentialContent, executionContent, ToolLayout.disclosure("Installation & Updates", installation),
        ], spacing: 24, bordered: true))
        selectTab()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func toolbarItem(_ identifier: String, title: String, symbol: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .init(identifier))
        item.label = title; item.toolTip = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.target = self; item.action = action
        return item
    }

    @objc private func selectTab() {
        credentialContent.isHidden = tabs.selectedSegment != 0
        executionContent.isHidden = tabs.selectedSegment != 1
    }
    @objc private func openHomepage() { NSWorkspace.shared.open(homepage) }
    @objc private func openSource() { NSWorkspace.shared.open(source) }
}
