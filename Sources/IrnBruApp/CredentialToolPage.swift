import AppKit
import SwiftUI

@MainActor final class CredentialToolPage: NSStackView {
    let execution: GitHubView
    private var executionHeading: NSTextField!
    private var signInAndPreview: NSStackView?
    private let homepage: URL
    private let source: URL
    private(set) lazy var toolbarItems = [
        toolbarItem("ToolHomepage", title: "Homepage", symbol: "globe", action: #selector(openHomepage)),
        toolbarItem("ToolSource", title: "Source on GitHub", symbol: "chevron.left.forwardslash.chevron.right", action: #selector(openSource)),
    ]

    init(homepage: String, source: String, previewPage: URL? = nil, previewImage: URL? = nil, protections: [String], signInOptions: NSView? = nil, credentials: [NSView], loginCommand: String? = nil, execution: GitHubView, additionalToolbarItems: [NSToolbarItem] = []) {
        self.execution = execution
        self.homepage = URL(string: homepage)!
        self.source = URL(string: source)!
        super.init(frame: .zero)
        orientation = .vertical; alignment = .leading; spacing = 24

        let preview = NSHostingView(rootView: OpenGraphPreview(homepage: self.homepage, imagePage: previewPage, fallback: self.source, bundledImage: previewImage))
        preview.sizingOptions = []
        NSLayoutConstraint.activate([
            preview.widthAnchor.constraint(equalToConstant: 240),
            preview.heightAnchor.constraint(equalTo: preview.widthAnchor, multiplier: 1 / OpenGraphPreview.aspectRatio),
        ])
        let accessory: NSView = signInOptions.map { options in
            let row = NSStackView(views: [options, preview])
            row.orientation = .vertical
            row.distribution = .fill
            row.spacing = 20
            NSLayoutConstraint.activate([
                options.widthAnchor.constraint(equalTo: preview.widthAnchor),
                options.heightAnchor.constraint(equalTo: preview.heightAnchor),
                options.leadingAnchor.constraint(equalTo: row.leadingAnchor),
                preview.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            ])
            signInAndPreview = row
            return row
        } ?? preview
        addArrangedSubview(ToolLayout.section("How IrnBru protects this tool",
            protections.map { GlossaryLabel("•  \($0)") }, accessory: accessory, alignment: signInOptions == nil ? .centerY : .top))
        let credentialAccessory = loginCommand.map { NSHostingView(rootView: TerminalSnippet(command: $0).fixedSize()) }
        ToolLayout.addGroup("Credentials", credentials, to: self, accessory: credentialAccessory)
        executionHeading = ToolLayout.addGroup("Execution Control", [execution.view], to: self)
        ToolLayout.addGroup("Authorization History", [execution.history], to: self)
        toolbarItems.insert(contentsOf: additionalToolbarItems, at: 0)
    }

    func setExecutionProfile(_ profile: String?, title label: String? = nil) {
        execution.selectCredential(profile)
        let title = (label ?? profile).map { "Execution Control (\($0))" } ?? "Execution Control"
        executionHeading.stringValue = title
        executionHeading.setAccessibilityLabel(title)
    }

    override func setFrameSize(_ newSize: NSSize) {
        if let row = signInAndPreview {
            let orientation: NSUserInterfaceLayoutOrientation = newSize.width >= 880 ? .horizontal : .vertical
            if row.orientation != orientation { row.orientation = orientation }
        }
        super.setFrameSize(newSize)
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

struct TerminalPanelFill: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        Color(white: environment.colorScheme == .light ? 0.28 : 0.12)
    }
}

struct OutlinedTerminalPanel: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(TerminalPanelFill(), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                if colorScheme == .dark {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(.black, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

struct TerminalSnippet: View {
    let command: String
    var minHeight: CGFloat = 64

    var body: some View {
        Text("$ " + command)
            .font(.system(.body, design: .monospaced))
            .textSelection(.enabled)
            .padding(.leading, 14)
            .padding(.trailing, 36)
            .frame(minWidth: 240, minHeight: minHeight, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                CopyCommandButton(command: command)
                    .padding(8)
            }
            .foregroundStyle(.white)
            .background(TerminalPanelFill(), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CopyCommandButton: View {
    let command: String

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(command, forType: .string)
        } label: {
            Image(systemName: "doc.on.doc")
        }
        .buttonStyle(CopyButtonStyle())
        .accessibilityLabel("Copy " + command)
        .help("Copy " + command)
    }
}

private struct CopyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.4 : 1)
            .animation(configuration.isPressed ? nil : .easeOut(duration: 0.15), value: configuration.isPressed)
    }
}
