import AppKit
import IrnBruAuthorization
import IrnBruCore
import SwiftUI

@MainActor final class ScriptsView {
    private let state = ScriptSettingsState()
    private let peer: () -> EngineService?
    private var timer: Timer?
    private var loading = false
    private var generation = UUID()

    lazy var view: NSView = {
        let content = NSHostingView(rootView: ScriptSettings(state: state,
            refresh: { [weak self] in self?.refresh() },
            loadLaunchers: { [weak self] in self?.loadLaunchers() },
            endorse: { [weak self] record, choice in self?.endorse(record, choice: choice) },
            revoke: { [weak self] record in self?.revoke(record) }))
        content.sizingOptions = []
        return content
    }()

    init(peer: @escaping () -> EngineService?) {
        self.peer = peer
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

    private func endorse(_ record: ScriptBlessingSummary, choice: ScriptLauncherChoice) {
        guard !state.busy, let peer = peer(), state.selected?.revision == record.revision else { return }
        state.busy = true
        state.message = "Waiting for endorsement approval…"
        let token = generation
        peer.endorseScript(record.path, revision: record.revision.uuidString, launcher: choice.requirement,
                           runtime: choice.runtime.rawValue) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, generation == token else { return }
                state.busy = false
                state.message = error ?? "\(choice.name) is endorsed."
                refresh()
            }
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
    let endorse: (ScriptBlessingSummary, ScriptLauncherChoice) -> Void
    let revoke: (ScriptBlessingSummary) -> Void
    @State private var choosingLauncher = false

    var body: some View {
        HSplitView {
            scriptList
                .frame(minWidth: 190, idealWidth: 280, maxWidth: .infinity)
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
        .onAppear { refresh(); loadLaunchers() }
        .onChange(of: state.selectedPath) { choosingLauncher = false }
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
                            Text(verbatim: URL(fileURLWithPath: record.path).lastPathComponent)
                                .fixedSize(horizontal: false, vertical: true)
                            status(for: record)
                        }
                        .padding(.vertical, 3)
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
        GroupBox(state.selectedPath == nil ? "Bless a script" : "This script has no Blessing") {
            VStack(alignment: .leading, spacing: 10) {
                if let path = state.selectedPath { scriptPath(path).textSelection(.enabled) }
                Text("Run this command in Terminal and review the script when IrnBru prompts you. After blessing, run it with bru run.")
                    .foregroundStyle(.secondary)
                TerminalSnippet(command: state.selectedPath.map(blessCommand) ?? "bru bless ./script.sh", minHeight: 40)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private func configuration(_ record: ScriptBlessingSummary) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("Script details") {
                VStack(alignment: .leading, spacing: 8) {
                    LabeledContent("File") { scriptPath(record.path).textSelection(.enabled) }
                    LabeledContent("Interpreter") { Text(record.declaration.interpreter).monospaced().textSelection(.enabled) }
                    if let warning = record.declaration.interpreterWarning {
                        Label("Interpreter can run unreviewed code", systemImage: "exclamationmark.triangle.fill")
                            .font(.headline)
                            .foregroundStyle(.orange)
                        Text(warning)
                    }
                    if record.fileStatus == .changed || record.fileStatus == .unavailable {
                        Text(record.fileStatus == .changed ? "The file changed. Run bru bless again to review the update." : "The reviewed file cannot currently be opened.")
                            .foregroundStyle(.secondary)
                    }
                    if record.fileStatus == .changed {
                        TerminalSnippet(command: blessCommand(record.path), minHeight: 40)
                    }
                    DisclosureGroup("Review fingerprint") {
                        Text(record.digest).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.vertical, 4)
            }
            GroupBox("Declared permissions") {
                VStack(alignment: .leading, spacing: 8) {
                    if record.declaration.inherit {
                        Text("Uses the caller’s tool gate policies.")
                    } else if record.declaration.capabilities.isEmpty {
                        Text("Tool requests require approval.")
                    } else {
                        ForEach(record.declaration.capabilities.keys.sorted(), id: \.self) { gate in
                            LabeledContent(gate, value: record.declaration.capabilities[gate]?.title ?? "")
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            GroupBox("Verified Launchers") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Endorsed launchers can run this script without asking each time.")
                        .foregroundStyle(.secondary)
                    ForEach(record.endorsedLaunchers.sorted { $0.key < $1.key }, id: \.key) { requirement, runtime in
                        LabeledContent(state.launcherNames[requirement] ?? requirement, value: runtime.title)
                            .help(requirement)
                    }
                    Button("Add Verified Launcher…") {
                        choosingLauncher = true
                        loadLaunchers()
                    }
                    .disabled(state.busy || record.fileStatus == .changed || record.fileStatus == .unavailable)
                    .popover(isPresented: $choosingLauncher, arrowEdge: .bottom) { launcherPicker(record) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            Button("Revoke Blessing…", role: .destructive) { revoke(record) }
                .disabled(state.busy)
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
                    endorse(record, choice)
                } label: {
                    LabeledContent(choice.name, value: choice.runtime.title)
                }
                .disabled(record.endorsedLaunchers[choice.requirement] == choice.runtime)
                .help(choice.requirement)
            }
        }
    }

    @ViewBuilder private func status(for record: ScriptBlessingSummary) -> some View {
        switch record.fileStatus {
        case .reviewed, nil:
            Label("Reviewed", systemImage: "checkmark.circle").foregroundStyle(.secondary).font(.caption)
        case .changed:
            Label("Needs review", systemImage: "exclamationmark.circle").foregroundStyle(.orange).font(.caption)
        case .unavailable:
            Label("Unavailable", systemImage: "questionmark.circle").foregroundStyle(.secondary).font(.caption)
        }
    }

    private func blessCommand(_ path: String) -> String {
        "bru bless '" + path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
