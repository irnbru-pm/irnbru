import IrnBruAuthorization
import IrnBruCore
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

    init(focus: ApprovalWindowFocus = AppPreferences.approvalWindowFocus,
         associations: [FocusAssociation] = AppPreferences.focusAssociations,
         expanded: Bool = false) {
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
            FocusHelperPicker(scan: item.scan, associations: $associations)
        }
    }

    private var associationList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Associations affect focus only. Helpers don’t inherit app permissions.")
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
                            Text(pair.helperName).help(pair.helperKey)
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
    @Environment(\.dismiss) private var dismiss
    @State private var selection: String?

    var body: some View {
        let app = scan.preferences
        let added = Set(associations.filter { $0.appKey == scan.requirement }.map(\.helperKey))
        let key = selection.flatMap { app.helpers[$0] }
        VStack(alignment: .leading, spacing: 12) {
            Text("Focus approvals when \(app.name) is active").font(.headline)
            NestedHelperList(scan: app, selected: added, showRuntimeWarnings: false, selection: $selection)
            Text("Copies with the same signing identity also match, even outside the app. This grants no permissions.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Association") {
                    guard let key, let selection else { return }
                    associations.append(FocusAssociation(appName: app.name, appKey: scan.requirement,
                        helperName: (selection as NSString).lastPathComponent, helperKey: key))
                    dismiss()
                }
                .disabled(key == nil || key.map(added.contains) == true)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560, height: 400)
    }
}
