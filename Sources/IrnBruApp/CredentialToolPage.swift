import AppKit
import SwiftUI

@MainActor final class CredentialToolPage: NSStackView {
    private let homepage: URL
    private let source: URL
    private(set) lazy var toolbarItems = [
        toolbarItem("ToolHomepage", title: "Homepage", symbol: "globe", action: #selector(openHomepage)),
        toolbarItem("ToolSource", title: "Source on GitHub", symbol: "chevron.left.forwardslash.chevron.right", action: #selector(openSource)),
    ]

    init(homepage: String, source: String, previewPage: URL? = nil, protections: [String], credentials: [NSView], execution: NSView, installation: [NSView]) {
        self.homepage = URL(string: homepage)!
        self.source = URL(string: source)!
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 24

        let preview = NSHostingView(rootView: OpenGraphPreview(homepage: self.homepage, imagePage: previewPage, fallback: self.source))
        preview.sizingOptions = []
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 240),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 1 / OpenGraphPreview.aspectRatio),
        ])
        addArrangedSubview(ToolLayout.section("How IrnBru protects this tool",
            protections.map { NSTextField(wrappingLabelWithString: "•  \($0)") }, accessory: preview))
        for (title, controls) in [("Credentials", credentials), ("Execution Control", [execution])] {
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 13, weight: .semibold)
            heading.setAccessibilityRole(.init(rawValue: "AXHeading"))
            heading.setAccessibilityLabel(title)
            addArrangedSubview(heading)
            setCustomSpacing(8, after: heading)
            addArrangedSubview(ToolLayout.card(controls, fillColor: .quaternarySystemFill))
        }
        addArrangedSubview(ToolLayout.disclosure("Installation & Updates", installation))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func toolbarItem(_ identifier: String, title: String, symbol: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .init(identifier))
        item.label = title; item.toolTip = title
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        item.target = self; item.action = action
        return item
    }

    @objc private func openHomepage() { NSWorkspace.shared.open(homepage) }
    @objc private func openSource() { NSWorkspace.shared.open(source) }
}
