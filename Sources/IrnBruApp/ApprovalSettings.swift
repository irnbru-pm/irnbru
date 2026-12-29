import IrnBruAuthorization
import IrnBruCore
import IrnBruUI
import SwiftUI
import UniformTypeIdentifiers

struct ApprovalSettings: View {
    @State private var playSound = AppPreferences.playApprovalSound
    @State private var varySound = AppPreferences.varyApprovalSoundByFocus
    @State private var focus: ApprovalWindowFocus
    @State private var shortcut = AppPreferences.approvalShortcut
    @State private var associations: [FocusAssociation]
    @State private var expanded: Bool
    @State private var choosingApp = false
    @State private var scanning = false
    @State private var candidate: Candidate?
    @State private var failure: String?

    let peer: () -> EngineService?

    init(focus: ApprovalWindowFocus = AppPreferences.approvalWindowFocus,
         associations: [FocusAssociation] = AppPreferences.focusAssociations,
         expanded: Bool = false, peer: @escaping () -> EngineService? = { nil }) {
        self.peer = peer
        _focus = State(initialValue: focus)
        _associations = State(initialValue: associations)
        _expanded = State(initialValue: expanded)
    }

    private struct Candidate: Identifiable {
        let scan: LauncherScan
        var id: String { scan.requirement }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Play a sound for approval requests", isOn: $playSound)
                    .onChange(of: playSound) { AppPreferences.playApprovalSound = playSound }
                Toggle("Use a softer, lower sound when the window doesn’t take focus", isOn: $varySound)
                    .padding(.leading, 20)
                    .disabled(!playSound)
                    .onChange(of: varySound) { AppPreferences.varyApprovalSoundByFocus = varySound }
            }
            .toggleStyle(.checkbox)

            Picker("Approval window focus", selection: $focus) {
                Text("Never make window active").tag(ApprovalWindowFocus.never)
                Text("Only if the approval came from the active app").tag(ApprovalWindowFocus.activeApp)
                Text("Always make approval window active").tag(ApprovalWindowFocus.always)
            }
            .onChange(of: focus) { AppPreferences.approvalWindowFocus = focus }

            if focus == .activeApp {
                DisclosureGroup("Additional app associations", isExpanded: $expanded) {
                    associationList
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Picker("Keyboard shortcut to approve", selection: $shortcut) {
                    Text("No keyboard shortcut").tag(ApprovalShortcut.none)
                    Text("Enter").tag(ApprovalShortcut.enter)
                    Text("⌘ Enter").tag(ApprovalShortcut.commandEnter)
                }
                .onChange(of: shortcut) { AppPreferences.approvalShortcut = shortcut }
                Text("The shortcut is unavailable while Touch ID is required and listening.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .fixedSize()
        .onChange(of: associations) { AppPreferences.focusAssociations = associations }
        .fileImporter(isPresented: $choosingApp, allowedContentTypes: [.applicationBundle]) { result in
            scanning = true
            Task { @MainActor in
                defer { scanning = false }
                do {
                    candidate = Candidate(scan: try await LauncherScan.inspect(result.get()))
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
        .alert("Couldn’t inspect application", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") {} } message: { Text(failure ?? "") }
        .sheet(item: $candidate) { item in
            FocusHelperPicker(scan: item.scan, associations: $associations, peer: peer)
        }
    }

    private var associationList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Associations affect focus only. They grant no permissions.")
                .font(.callout).foregroundStyle(.secondary)
            if !associations.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 24) {
                    GridRow {
                        Text("When this app is active")
                        Text("Also focus approvals from")
                    }.font(.caption).foregroundStyle(.secondary)
                    ForEach(associations, id: \.self) { pair in
                        GridRow {
                            Text(pair.appName).help(pair.appKey)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(pair.helperName).help(pair.source.key)
                                TeamWarning(app: pair.appKey, source: pair.source.key)
                            }
                            Button("Remove association for \(pair.helperName)", systemImage: "minus.circle") {
                                associations.removeAll { $0 == pair }
                            }.labelStyle(.iconOnly).buttonStyle(.borderless)
                        }
                    }
                }
            }
            Button(scanning ? "Scanning…" : "Add Association…", systemImage: "plus") {
                choosingApp = true
            }.disabled(scanning)
        }
        .padding(.top, 6)
    }
}

private struct FocusHelperPicker: View {
    let scan: LauncherScan
    @Binding var associations: [FocusAssociation]
    let peer: () -> EngineService?
    @Environment(\.dismiss) private var dismiss
    @State private var useLauncher = true
    @State private var helperPath: String?
    @State private var launcher: String?
    private struct Launcher: Identifiable {
        let id: String
        let name: String
    }

    @State private var launchers: [Launcher] = []
    @State private var status = "Loading Verified Launchers…"

    private var candidate: FocusAssociation? {
        let app = scan.preferences
        if useLauncher {
            guard let launcher, let name = launchers.first(where: { $0.id == launcher })?.name else { return nil }
            return FocusAssociation(appName: app.name, appKey: scan.requirement,
                                    helperName: name, source: .verifiedLauncher(launcher))
        }
        guard let helperPath, let key = app.helpers[helperPath] else { return nil }
        return FocusAssociation(appName: app.name, appKey: scan.requirement,
                                helperName: (helperPath as NSString).lastPathComponent, source: .bundledHelper(key))
    }

    var body: some View {
        let app = scan.preferences
        let added = Set(associations.filter { $0.appKey == scan.requirement }.map(\.source))
        VStack(alignment: .leading, spacing: 12) {
            Text("Focus approvals when \(app.name) is active").font(.headline)
            Picker("Approval source", selection: $useLauncher) {
                Text("Verified Launcher").tag(true)
                Text("Bundled Helper").tag(false)
            }.pickerStyle(.segmented)
            if useLauncher {
                List(selection: $launcher) {
                    ForEach(launchers) { item in
                        let key = item.id
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(item.name)
                                if added.contains(.verifiedLauncher(key)) {
                                    Label("Added", systemImage: "checkmark").font(.caption)
                                }
                            }
                            Text(launcherBundleIdentifier(key) ?? key).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            TeamWarning(app: scan.requirement, source: key)
                        }.help(key).tag(key)
                    }
                }.overlay { if launchers.isEmpty { Text(status).foregroundStyle(.secondary) } }
            } else {
                NestedHelperList(scan: app, selected: Set(added.compactMap {
                    if case .bundledHelper(let key) = $0 { return key }
                    return nil
                }), showRuntimeWarnings: false, selection: $helperPath)
            }
            if let candidate {
                TeamWarning(app: scan.requirement, source: candidate.source.key, detailed: true)
            }
            Text(useLauncher
                 ? "Any session using this Verified Launcher can trigger focus. This grants no permissions."
                 : "Copies with the same signing identity also match, even outside the app. This grants no permissions.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Association") {
                    guard let candidate else { return }
                    associations.append(candidate)
                    dismiss()
                }
                .disabled(candidate.map { added.contains($0.source) } ?? true)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 440)
        .onAppear {
            guard let peer = peer() else { status = "Connect to the menu helper to load launchers."; return }
            peer.launcherSettings { data, error in
                Task { @MainActor in
                    guard let data, let snapshot = try? JSONDecoder().decode(LauncherSettingsSnapshot.self, from: data) else {
                        status = error ?? "Launcher settings unavailable."
                        return
                    }
                    launchers = snapshot.launcherNames.compactMap { key, name -> Launcher? in
                        guard snapshot.isListed(key), key != scan.requirement else { return nil }
                        return Launcher(id: key, name: launcherDisplayName(key, saved: name))
                    }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
                    status = "Add a launcher in Verified Launchers first."
                }
            }
        }
    }
}

enum TeamComparison: Equatable {
    case same, different, unavailable

    static func compare(_ app: String, _ source: String) -> Self {
        guard let active = launcherTeamIdentifier(app), let requester = launcherTeamIdentifier(source) else {
            return .unavailable
        }
        return active == requester ? .same : .different
    }
}

private struct TeamWarning: View {
    let app: String
    let source: String
    var detailed = false

    var body: some View {
        let active = launcherTeamIdentifier(app)
        let requester = launcherTeamIdentifier(source)
        let comparison = TeamComparison.compare(app, source)
        if comparison != .same {
            let details = "Active app \(active ?? "unknown") · Approval source \(requester ?? "unknown")"
            VStack(alignment: .leading, spacing: 2) {
                Label(comparison == .unavailable ? "Team ID unavailable" : "Different Team ID",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color(nsColor: .reviewWarning)).fontWeight(.medium)
                if detailed { Text(details) }
            }.font(.caption).help(details)
        }
    }
}
