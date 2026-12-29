import SwiftUI
import IrnBruAuthorization
import IrnBruUI

struct GateHistoryView: View {
    let events: [GateEvent]
    var grants: [GrantSummary] = []
    var endGrant: (UUID) -> Void = { _ in }
    var pending: [ApprovalSummary] = []
    var submitting = Set<UUID>()
    var actionsEnabled = true
    var decide: (UUID, String) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(pending) { request in
                PendingApprovalRow(request: request, canDecide: actionsEnabled && !submitting.contains(request.id)) {
                    decide(request.id, $0)
                }
                .background(ApprovalAnchor(id: request.id))
                if request.id != pending.last?.id || !events.isEmpty { Divider() }
            }
            // A live grant can outlast its entry in the bounded history.
            ForEach(grants.filter { grant in !events.contains { $0.id == grant.id } }) { grant in
                openGrant(grant)
            }
            if events.isEmpty && pending.isEmpty && grants.isEmpty {
                Text("No authorization events this session.")
                    .foregroundStyle(.secondary)
            }
            ForEach(events) { event in
                if event.id != events.first?.id { Divider() }
                DisclosureGroup {
                    Text(event.details)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(event.outcome.rawValue).fontWeight(.semibold)
                        Text(event.operation + " · " + event.launcher)
                        Spacer()
                        Text(event.date.formatted(date: .abbreviated, time: .standard))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                if let grant = grants.first(where: { $0.id == event.id }) {
                    openGrant(grant)
                        .padding(.leading, 12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
    private func openGrant(_ grant: GrantSummary) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label("Gate open · \(grant.remaining)s remaining", systemImage: "clock")
                .monospacedDigit()
            Text(grant.name).foregroundStyle(.secondary)
            Button("End") { endGrant(grant.id) }
                .disabled(!actionsEnabled)
                .accessibilityLabel("End temporary access for " + grant.name)
        }
        .font(.subheadline)
    }
}

private struct PendingApprovalRow: View {
    @State private var trustChoice: Bool?
    private var trusting: Bool { trustChoice ?? request.defaultsToTrust }
    let request: ApprovalSummary
    let canDecide: Bool
    let decide: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(request.title).font(.headline)
                Spacer()
                Label("Pending", systemImage: "clock").font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Text(request.launcher + " · " + request.classification)
            if let command = request.command {
                Text(command).font(.system(.body, design: .monospaced)).textSelection(.enabled)
            }
            if let keys = request.signingKeys, let slot = request.signingSlot {
                Picker("Signing key", selection: Binding(get: { slot }, set: { next in
                    if let key = keys.first(where: { $0.slot == next }) { decide(key.action) }
                })) {
                    ForEach(keys, id: \.slot) { key in Text(key.label).tag(key.slot).help(key.fingerprint) }
                }
                .disabled(!canDecide)
            } else if let name = request.signingKeyName {
                Text("Signing key: " + name)
            }
            if let git = request.gitSSHDetails { Text(git) }
            if let reason = request.approvalReason { Text(reason) }
            if let notice = request.windowNotice {
                Text(notice).foregroundStyle(.secondary)
            }
            DisclosureGroup("Request details") {
                Text(request.details)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let label = request.trustLabel, let explanation = request.trustExplanation, let signature = request.trustIdentity {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Toggle(label, isOn: Binding(get: { trusting }, set: { trustChoice = $0 }))
                            .toggleStyle(.checkbox).bold().disabled(!canDecide)
                        Spacer()
                        Button("Learn More ↗") { NSWorkspace.shared.open(ApprovalSummary.intermediaryGuide) }.buttonStyle(.link)
                            .foregroundStyle(Color(nsColor: .irnBruAccentInk))
                    }
                    Text(explanation)
                    Text(signature).font(.caption).foregroundStyle(.secondary)
                }
                .padding(10)
                .background(.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack {
                Button("Deny") { decide("deny") }
                Button(request.approvalTitle(trusting: trusting)) {
                    decide(trusting && request.intermediaryName != nil ? "allowIntermediary" : request.primaryAllowAction)
                }
                if request.offersWindowChoice {
                    Button(request.approvalDuration.allowTitle) { decide("allowTimed") }
                }
                if request.canDenyTwoMinutes || request.configurableParents?.isEmpty == false {
                    Menu("More") {
                        if request.canDenyTwoMinutes {
                            Button("Deny for 2 Minutes") { decide("denyTwoMinutes") }
                        }
                        if request.configurableParents?.isEmpty == false {
                            Button("Configure Gate…") { decide("configure") }
                        }
                    }
                    .fixedSize()
                }
            }
            .disabled(!canDecide)
        }
        .padding(.vertical, 4)
    }
}

// Give the enclosing AppKit scroll view the bounds of this SwiftUI row.
private struct ApprovalAnchor: NSViewRepresentable {
    let id: UUID

    func makeNSView(context: Context) -> ApprovalRowAnchor { ApprovalRowAnchor() }
    func updateNSView(_ view: ApprovalRowAnchor, context: Context) { view.requestID = id }
}

final class ApprovalRowAnchor: NSView {
    var requestID: UUID?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
