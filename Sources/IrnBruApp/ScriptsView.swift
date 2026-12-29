import AppKit
import IrnBruAuthorization
import IrnBruCore
import IrnBruUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor final class ScriptsView: NSObject, NSToolbarItemValidation {
    private let state = ScriptSettingsState()
    private let peer: () -> EngineService?
    private var timer: Timer?
    private var loading = false
    private var generation = UUID()

    lazy var openInEditorItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .init("OpenBlessedScriptInEditor"))
        item.label = "Open in Editor"
        item.toolTip = "Open the selected script in the default text editor"
        item.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(openSelectedInEditor)
        return item
    }()

    lazy var revealInFinderItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .init("RevealBlessedScriptInFinder"))
        item.label = "Reveal in Finder"
        item.toolTip = "Show the selected script in Finder"
        item.image = NSImage(systemSymbolName: "folder", accessibilityDescription: item.label)
        item.target = self
        item.action = #selector(revealSelectedInFinder)
        return item
    }()

    lazy var revokeItem: NSToolbarItem = {
        let item = NSToolbarItem(itemIdentifier: .init("RevokeScriptBlessing"))
        item.title = "Revoke Blessing"
        item.label = item.title
        item.isBordered = true
        item.toolTip = "Revoke the selected script’s blessing"
        item.target = self
        item.action = #selector(revokeSelected)
        return item
    }()

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        guard let record = state.selected, !state.busy else { return false }
        return item === revokeItem || record.fileStatus != .unavailable
    }

    @objc private func openSelectedInEditor() {
        guard let record = state.selected, validateToolbarItem(openInEditorItem) else { return }
        let workspace = NSWorkspace.shared
        guard let editor = workspace.urlForApplication(toOpen: .plainText)
                ?? workspace.urlForApplication(withBundleIdentifier: "com.apple.TextEdit") else {
            state.message = "No text editor is available."
            return
        }
        let file = URL(fileURLWithPath: record.path)
        workspace.open([file], withApplicationAt: editor, configuration: .init()) { [weak self] _, error in
            guard let error else { return }
            Task { @MainActor in
                guard let self, self.state.selectedPath == file.path else { return }
                self.state.message = error.localizedDescription
            }
        }
    }

    @objc private func revealSelectedInFinder() {
        guard let record = state.selected, validateToolbarItem(revealInFinderItem) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)])
    }

    @objc private func revokeSelected() {
        if let record = state.selected { revoke(record) }
    }

    lazy var view: NSView = {
        let content = NSHostingView(rootView: ScriptSettings(state: state,
            refresh: { [weak self] in self?.refresh() },
            loadLaunchers: { [weak self] in self?.loadLaunchers() },
            updateEndorsement: { [weak self] record, launcher, runtime in
                self?.updateEndorsement(record, launcher: launcher, runtime: runtime)
            }))
        content.sizingOptions = []
        return content
    }()

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
        super.init()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { [weak self] in
                guard let self, view.window?.isVisible == true, !view.isHiddenOrHasHiddenAncestor else { return }
                refresh()
            }
        }
    }

    func select(path: String) {
        if !state.busy { state.message = nil }
        state.collapsedDirectories.remove(URL(fileURLWithPath: path).deletingLastPathComponent())
        state.selectedPath = path
        refresh()
    }

    func invalidate() {
        generation = UUID()
        loading = false
        state.records = []
        state.didLoad = false
        state.busy = false
        state.loadingLaunchers = false
        state.launchers = []
        state.launcherNames = [:]
        state.launcherError = nil
        state.message = nil
        state.loadError = nil
    }

    private func refresh() {
        guard !loading, !state.busy, let peer = peer() else { return }
        loading = true
        let token = generation
        peer.scriptBlessings { [weak self] data, error in
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                loading = false
                guard let data, data.count <= 4 * 1024 * 1024,
                      let records = try? JSONDecoder().decode([ScriptBlessingSummary].self, from: data) else {
                    state.loadError = error ?? "Blessed Scripts unavailable."
                    return
                }
                state.didLoad = true
                state.loadError = nil
                state.records = records
                if state.selectedPath == nil { state.selectedPath = records.first?.path }
            }
        }
    }

    private func loadLaunchers() {
        guard !state.busy, !state.loadingLaunchers, let peer = peer() else { return }
        state.loadingLaunchers = true
        state.launcherError = nil
        let token = generation
        peer.launcherSettings { [weak self] data, error in
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                state.loadingLaunchers = false
                guard let data, let snapshot = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                    state.launcherError = error ?? "Verified Launchers unavailable."
                    return
                }
                state.launcherNames = snapshot.launcherNames
                state.launchers = snapshot.launcherNames.sorted { ($0.value, $0.key) < ($1.value, $1.key) }.compactMap { id, name in
                    guard let runtime = snapshot.scriptRuntime(for: id) else { return nil }
                    return ScriptLauncherChoice(requirement: id, name: name, runtime: runtime)
                }
            }
        }
    }

    private func updateEndorsement(_ record: ScriptBlessingSummary, launcher: String, runtime: LauncherRuntimeRequirement?) {
        guard !state.busy, let peer = peer(), state.selected?.revision == record.revision else { return }
        state.busy = true
        state.message = "Waiting for endorsement approval…"
        let token = generation
        let reply: @Sendable (String?) -> Void = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                state.busy = false
                state.message = error ?? (runtime == nil ? "Launcher endorsement removed." : "Launcher endorsed.")
                refresh()
            }
        }
        if let runtime {
            peer.endorseScript(record.path, revision: record.revision.uuidString, launcher: launcher, runtime: runtime.rawValue, reply: reply)
        } else {
            peer.removeScriptEndorsement(record.path, revision: record.revision.uuidString, launcher: launcher, reply: reply)
        }
    }

    private func revoke(_ record: ScriptBlessingSummary) {
        guard !state.busy, let peer = peer(), state.selected?.revision == record.revision else { return }
        state.busy = true
        state.message = "Waiting for revocation approval…"
        let token = generation
        peer.revokeScript(record.path, revision: record.revision.uuidString) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                state.busy = false
                state.message = error ?? "Blessing revoked."
                if error == nil, state.selectedPath == record.path { state.selectedPath = nil }
                refresh()
            }
        }
    }
}

private struct ScriptLauncherChoice: Identifiable {
    let requirement: String
    let name: String
    let runtime: LauncherRuntimeRequirement
    var id: String { requirement }
}

@Observable @MainActor private final class ScriptSettingsState {
    var records: [ScriptBlessingSummary] = []
    var collapsedDirectories: Set<URL> = []
    var selectedPath: String?
    var didLoad = false
    var busy = false
    var loadingLaunchers = false
    var launchers: [ScriptLauncherChoice] = []
    var launcherNames: [String: String] = [:]
    var message: String?
    var loadError: String?
    var launcherError: String?

    var selected: ScriptBlessingSummary? { records.first { $0.path == selectedPath } }
}

@MainActor private struct ScriptSettings: View {
    let state: ScriptSettingsState
    let refresh: () -> Void
    let loadLaunchers: () -> Void
    let updateEndorsement: (ScriptBlessingSummary, String, LauncherRuntimeRequirement?) -> Void
    @State private var selectedLauncher: String?
    @State private var choosingLauncher = false

    var body: some View {
        HSplitView {
            scriptList
                .frame(minWidth: 190, idealWidth: 320, maxWidth: 375)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let record = state.selected { configuration(record).id(record.path) }
                    else if state.didLoad { setup }
                    else if state.loadError == nil { ProgressView("Loading Blessed Scripts…").controlSize(.small) }
                    if let error = state.loadError { Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                    if let message = state.message { Text(message).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
        .groupBoxStyle(ScriptSectionStyle())
        .onAppear { refresh(); loadLaunchers() }
        .onChange(of: state.selectedPath) { choosingLauncher = false; selectedLauncher = nil }
    }

    private var scriptList: some View {
        let directories = Dictionary(grouping: state.records) {
            URL(fileURLWithPath: $0.path).deletingLastPathComponent()
        }
        return List(selection: Binding(get: { state.selectedPath }, set: { selection in
            guard let selection else { return }
            state.selectedPath = selection
            state.message = nil
        })) {
            ForEach(directories.sorted { $0.key.path < $1.key.path }, id: \.key) { directory, scripts in
                DisclosureGroup(isExpanded: Binding(
                    get: { !state.collapsedDirectories.contains(directory) },
                    set: { expanded in
                        if expanded { state.collapsedDirectories.remove(directory) }
                        else { state.collapsedDirectories.insert(directory) }
                    }
                )) {
                    ForEach(scripts, id: \.path) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: URL(fileURLWithPath: record.path).lastPathComponent)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                                reviewStatus(record.fileStatus)
                                    .font(.caption)
                                    .fixedSize()
                            }
                            Text(verbatim: permissionSummary(for: record))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 3)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .tag(record.path)
                    }
                } label: {
                    Label((directory.path as NSString).abbreviatingWithTildeInPath, systemImage: "folder")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .listStyle(.inset)
        .accessibilityLabel("Blessed Scripts")
        .disabled(state.busy)
    }

    private func scriptPath(_ path: String) -> Text {
        let abbreviated = (path as NSString).abbreviatingWithTildeInPath
        let filenameStart = abbreviated.lastIndex(of: "/").map { abbreviated.index(after: $0) } ?? abbreviated.startIndex
        let directory = Text(verbatim: String(abbreviated[..<filenameStart])).foregroundStyle(.secondary)
        let filename = Text(verbatim: String(abbreviated[filenameStart...])).foregroundStyle(.primary)
        return Text("\(directory)\(filename)")
    }

    private var setup: some View {
        GroupBox(state.selectedPath == nil ? "Bless a Script" : "This Script Has No Blessing") {
            VStack(alignment: .leading, spacing: 10) {
                if let path = state.selectedPath { scriptPath(path).textSelection(.enabled) }
                Text("Run this command in Terminal and review the script when IrnBru prompts you. After blessing, run it with bru run.")
                    .foregroundStyle(.secondary)
                TerminalSnippet(command: state.selectedPath.map(blessCommand) ?? "bru bless ./script.sh", minHeight: 40)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func configuration(_ record: ScriptBlessingSummary) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            GroupBox("Script Details") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("File") { scriptPath(record.path).textSelection(.enabled) }
                    LabeledContent("Interpreter") { Text(record.declaration.interpreter).monospaced().textSelection(.enabled) }
                    if let warning = record.declaration.interpreterWarning {
                        Label("Interpreter can run unreviewed code", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(Color(nsColor: .reviewWarning))
                        Text(warning)
                    }
                    if record.fileStatus == .changed || record.fileStatus == .unavailable {
                        Text(record.fileStatus == .changed ? "The file changed. Run bru bless again to review the update." : "The reviewed file cannot currently be opened.")
                            .foregroundStyle(.secondary)
                    }
                    if record.fileStatus == .changed {
                        TerminalSnippet(command: blessCommand(record.path), minHeight: 40)
                    }
                    DisclosureGroup("Review Fingerprint") {
                        Text(record.digest).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            GroupBox("Declared Permissions") {
                VStack(alignment: .leading, spacing: 8) {
                    if record.declaration.inherit {
                        Text("Uses the caller’s tool gate policies.")
                    } else if record.declaration.capabilities.isEmpty {
                        Text("Tool requests require approval.")
                    } else {
                        let permissions = record.declaration.capabilities.map {
                            PermissionRow(gate: $0.key, access: $0.value.title)
                        }.sorted { $0.gate < $1.gate }
                        let gateWidth = (["Gate"] + permissions.map(\.gate)).map {
                            ($0 as NSString).size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .body)]).width
                        }.max() ?? 0
                        Table(permissions) {
                            TableColumn("Gate") { Text(verbatim: $0.gate).help($0.gate) }
                                .width(ceil(gateWidth) + 24)
                            TableColumn("Access", value: \.access)
                        }
                        .accessibilityLabel("Declared permissions")
                        .scrollDisabled(true)
                        // Include the native table header and inset rows in the outer scroll view.
                        .frame(height: 43 + CGFloat(permissions.count) * 24)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .groupBoxStyle(ScriptSectionStyle(isTable: !record.declaration.inherit && !record.declaration.capabilities.isEmpty))
            GroupBox("Verified Launchers") {
                VStack(alignment: .leading, spacing: 8) {
                    if !record.endorsedLaunchers.isEmpty {
                        List(selection: $selectedLauncher) {
                            ForEach(record.endorsedLaunchers.keys.sorted(), id: \.self) { requirement in
                                ScriptLauncherIdentity(requirement: requirement, savedName: state.launcherNames[requirement])
                                    .id(state.launcherNames[requirement])
                                    .frame(maxWidth: .infinity, minHeight: 44)
                                    .tag(requirement)
                                    .help(requirement)
                            }
                        }
                        .listStyle(.inset)
                        .accessibilityLabel("Endorsed launchers")
                        .scrollDisabled(true)
                        .frame(height: 20 + CGFloat(record.endorsedLaunchers.count) * 52)
                    }
                    HStack(spacing: 12) {
                        Text("Endorsed launchers can run this script without asking each time.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        ControlGroup {
                            Button("Add Verified Launcher…", systemImage: "plus") {
                                choosingLauncher = true
                                loadLaunchers()
                            }
                            .disabled(record.fileStatus == .changed || record.fileStatus == .unavailable)
                            .help("Add Verified Launcher…")
                            Button("Remove Launcher Endorsement…", systemImage: "minus") {
                                if let selectedLauncher { updateEndorsement(record, selectedLauncher, nil) }
                            }
                            .disabled(selectedLauncher.flatMap { record.endorsedLaunchers[$0] } == nil)
                            .help("Remove the selected launcher’s endorsement")
                        }
                        .labelStyle(.iconOnly)
                        .fixedSize()
                        .disabled(state.busy)
                        .popover(isPresented: $choosingLauncher, arrowEdge: .bottom) { launcherPicker(record) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func launcherPicker(_ record: ScriptBlessingSummary) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Endorse a Verified Launcher").font(.headline)
            if state.loadingLaunchers { ProgressView().controlSize(.small) }
            else if let error = state.launcherError { Text(error).foregroundStyle(.secondary) }
            else if state.launchers.isEmpty {
                Text("Add a launcher on the Verified Launchers page first.").foregroundStyle(.secondary)
            } else {
                ViewThatFits(in: .vertical) {
                    launcherRows(record).fixedSize(horizontal: false, vertical: true)
                    ScrollView { launcherRows(record) }
                        .frame(height: 240)
                }
                .frame(maxHeight: 240)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 355, alignment: .leading)
        .padding()
    }

    private func launcherRows(_ record: ScriptBlessingSummary) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(state.launchers) { choice in
                Button {
                    choosingLauncher = false
                    updateEndorsement(record, choice.requirement, choice.runtime)
                } label: {
                    Text(verbatim: launcherDisplayName(choice.requirement, saved: choice.name))
                }
                .disabled(record.endorsedLaunchers[choice.requirement] == choice.runtime)
                .help(choice.requirement)
            }
        }
    }

    @ViewBuilder private func reviewStatus(_ status: ScriptBlessingSummary.FileStatus?) -> some View {
        switch status {
        case .reviewed, nil:
            Label("Reviewed", systemImage: "checkmark.circle").foregroundStyle(.secondary)
        case .changed:
            Label("Needs review", systemImage: "exclamationmark.circle").foregroundStyle(Color(nsColor: .reviewWarning))
        case .unavailable:
            Label("Unavailable", systemImage: "questionmark.circle").foregroundStyle(.secondary)
        }
    }

    private func permissionSummary(for record: ScriptBlessingSummary) -> String {
        let permissions = record.declaration.capabilities.count
        let launchers = record.endorsedLaunchers.count
        let permissionText = permissions == 1 ? "1 Declared Permission" : "\(permissions) Declared Permissions"
        guard launchers > 0 else { return permissionText }
        let launcherText = launchers == 1 ? "1 Verified Launcher" : "\(launchers) Verified Launchers"
        return "\(permissionText) · \(launcherText)"
    }

    private func blessCommand(_ path: String) -> String {
        "bru bless '" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}

private struct ScriptLauncherIdentity: NSViewRepresentable {
    let requirement: String
    let savedName: String?

    func makeNSView(context: Context) -> NSView {
        launcherIdentityColumn(requirement, displayName: launcherDisplayName(requirement, saved: savedName)).0
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct PermissionRow: Identifiable {
    let gate: String
    let access: String
    var id: String { gate }
}

private struct ScriptSectionStyle: GroupBoxStyle {
    var isTable = false

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            configuration.label
                .font(.system(size: 13, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            if isTable {
                let shape = RoundedRectangle(cornerRadius: 10)
                configuration.content
                    .clipShape(shape)
                    .overlay { shape.strokeBorder(.separator, lineWidth: 0.5).allowsHitTesting(false) }
            } else {
                configuration.content
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(18)
                    .background(Color(nsColor: .quaternarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}
