import SwiftUI
import IrnBruAuthorization

struct GateHistoryView: View {
    let events: [GateEvent]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if events.isEmpty {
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
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}
